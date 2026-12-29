import 'dart:convert';
import 'dart:io';

import 'package:baocode/orchestrator/orchestrator_board.dart';
import 'package:baocode/orchestrator/orchestrator_board_io.dart';
import 'package:flutter_test/flutter_test.dart';

class _DelayedWorkerIdsStorage extends MemoryOrchestratorBoardStorage {
  _DelayedWorkerIdsStorage({String? initialWorkerIdsJson}) {
    if (initialWorkerIdsJson != null) {
      _initial = initialWorkerIdsJson;
    }
  }

  String? _initial;
  String? _persisted;
  int readRawCalls = 0;
  int writeRawCalls = 0;

  @override
  Future<String?> readRaw(String filename) async {
    readRawCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 15));
    return _persisted ?? _initial;
  }

  @override
  Future<void> writeRaw(String filename, String contents) async {
    writeRawCalls++;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _persisted = contents;
  }
}

void main() {
  group('formatting & path helpers', () {
    test(
      'formatOrchestratorShortModel strips provider and plugin prefixes',
      () {
        expect(formatOrchestratorShortModel(''), '');
        expect(formatOrchestratorShortModel('  inherit '), '');
        expect(
          formatOrchestratorShortModel('claude-opus-4-6'),
          'claude-opus-4-6',
        );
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
      },
    );

    test(
      'formatOrchestratorModelAndEffort combines model and effort cleanly',
      () {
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
      },
    );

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
      expect(
        normalizeOrchestratorScopePath(r'lib\foo\bar.dart'),
        'lib/foo/bar.dart',
      );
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

      final broadcast = OrchestratorMentions.parse(
        '@all freeze schema',
        roster,
      );
      expect(broadcast.isAll, isTrue);

      final emailIgnored = OrchestratorMentions.parse(
        'contact dev@worker.io and foo@all.com',
        roster,
      );
      expect(emailIgnored.mentions, isEmpty);
      expect(emailIgnored.isAll, isFalse);

      // Slash-delimited examples must NOT trigger broadcasts or partial backtracks.
      final slashExamples = OrchestratorMentions.parseDetailed(
        'Never send @all/@worker or foo/@all or @all/foo or @all/＠worker or @scope/pkg',
        roster,
      );
      expect(slashExamples.isAll, isFalse);
      expect(slashExamples.mentions, isEmpty);
      expect(slashExamples.unknown, isEmpty);

      // Standalone @all surrounded by normal punctuation / CJK still broadcasts.
      for (final valid in [
        '@all freeze schema',
        '(@all) freeze',
        'Thanks @all.',
        '@all，先停一下',
        '@all请暂停',
      ]) {
        expect(
          OrchestratorMentions.parse(valid, roster).isAll,
          isTrue,
          reason: 'Expected broadcast for "$valid"',
        );
      }
    });

    test('strips fenced code blocks and inline backticks before extracting mentions', () {
      const roster = ['前端', '后端', 'worker-1'];

      final inlineCode = OrchestratorMentions.parseDetailed(
        'Do not write `@all` or `` `@后端` `` in prose; ping @前端 instead.',
        roster,
      );
      expect(inlineCode.isAll, isFalse);
      expect(inlineCode.mentions, ['前端']);
      expect(inlineCode.unknown, isEmpty);

      const fencedText = '''
@后端 check this example:
```markdown
Post `@all` or @前端 or @ghost when testing.
```
~~~
@all @worker-1
~~~
Also cc @typo.
''';
      final fenced = OrchestratorMentions.parseDetailed(fencedText, roster);
      expect(fenced.isAll, isFalse);
      expect(fenced.mentions, ['后端']);
      expect(fenced.unknown, ['typo']);

      // Unmatched backtick stays literal and does not swallow real mentions.
      final unmatched = OrchestratorMentions.parse(
        'stray ` tick then @后端 please look',
        roster,
      );
      expect(unmatched.mentions, ['后端']);
    });

    test(
      'isDoneMessage detects leading [done] with optional mentions only',
      () {
        expect(OrchestratorMentions.isDoneMessage('[done] finished'), isTrue);
        expect(OrchestratorMentions.isDoneMessage('@指挥官 [done] 完成接口'), isTrue);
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
      },
    );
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

    test('foldOrchestratorBoard replays broadcastTargets deterministically without depending on live probes', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final baseEvents = [
        OrchestratorEvent(
          seq: 1,
          ts: t0,
          type: OrchestratorEventType.spawn,
          name: 'w1',
          sessionId: 's1',
          filesOwned: const ['lib/a/'],
          brief: 'A',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: t0.add(const Duration(seconds: 1)),
          type: OrchestratorEventType.spawn,
          name: 'w2',
          sessionId: 's2',
          filesOwned: const ['lib/b/'],
          brief: 'B',
        ),
        OrchestratorEvent(
          seq: 3,
          ts: t0.add(const Duration(seconds: 2)),
          type: OrchestratorEventType.spawn,
          name: 'w3',
          sessionId: 's3',
          filesOwned: const ['lib/c/'],
          brief: 'C',
        ),
        OrchestratorEvent(
          seq: 4,
          ts: t0.add(const Duration(seconds: 3)),
          type: OrchestratorEventType.post,
          from: 'w1',
          text: '@指挥官 [done] A done',
          mentions: const ['指挥官'],
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 5,
          ts: t0.add(const Duration(seconds: 4)),
          type: OrchestratorEventType.post,
          from: 'w2',
          text: '@指挥官 [done] B done',
          mentions: const ['指挥官'],
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 6,
          ts: t0.add(const Duration(seconds: 5)),
          type: OrchestratorEventType.pause,
          name: 'w2',
        ),
        OrchestratorEvent(
          seq: 7,
          ts: t0.add(const Duration(seconds: 6)),
          type: OrchestratorEventType.kill,
          name: 'w3',
        ),
      ];

      // 1. Legacy event without broadcastTargets NEVER reopens taskDone.
      final legacyEvents = [
        ...baseEvents,
        OrchestratorEvent(
          seq: 8,
          ts: t0.add(const Duration(seconds: 7)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@all legacy broadcast',
          isAll: true,
        ),
      ];
      final legacySnap = foldOrchestratorBoard(
        legacyEvents,
        probeMember: (name, sid) =>
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      );
      expect(legacySnap.memberByNameOrSession('w1')!.taskDone, isTrue);
      expect(legacySnap.memberByNameOrSession('w1')!.holdsWriteLock, isFalse);

      // 2. Persisted broadcastTargets: ['w1'] replays identically offline
      //    (probeMember == null) and with live probes!
      final targetedEvents = [
        ...baseEvents,
        OrchestratorEvent(
          seq: 8,
          ts: t0.add(const Duration(seconds: 7)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@all please rebase on main',
          isAll: true,
          broadcastTargets: const ['w1'],
        ),
      ];
      final offlineSnap = foldOrchestratorBoard(targetedEvents);
      final liveSnap = foldOrchestratorBoard(
        targetedEvents,
        probeMember: (name, sid) =>
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
      );
      for (final snap in [offlineSnap, liveSnap]) {
        expect(snap.memberByNameOrSession('w1')!.taskDone, isFalse);
        expect(snap.memberByNameOrSession('w1')!.holdsWriteLock, isTrue);
        expect(snap.memberByNameOrSession('w2')!.paused, isTrue);
        expect(snap.memberByNameOrSession('w2')!.taskDone, isTrue);
        expect(
          snap.memberByNameOrSession('w3')!.status,
          OrchestratorLiveStatus.killed,
        );
      }

      // 3. Round-trip empty broadcastTargets: [] distinguishes rejected/suppressed
      //    broadcast from legacy null.
      final rejectedEvent = OrchestratorEvent(
        seq: 9,
        ts: t0.add(const Duration(seconds: 8)),
        type: OrchestratorEventType.post,
        from: orchestratorCoordinatorName,
        text: '@all blocked',
        isAll: true,
        broadcastTargets: const [],
      );
      final decoded = OrchestratorEvent.tryParseJsonLine(
        rejectedEvent.toJsonLine(),
      )!;
      expect(decoded.broadcastTargets, isNotNull);
      expect(decoded.broadcastTargets, isEmpty);

      // 4. [done] post containing isAll: true emits ZERO viaAll edges and never
      //    reopens taskDone even if broadcastTargets were populated.
      final doneBcastSnap = foldOrchestratorBoard([
        ...baseEvents,
        OrchestratorEvent(
          seq: 8,
          ts: t0.add(const Duration(seconds: 7)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '[done] wrapped up @all',
          isAll: true,
          isDone: true,
          broadcastTargets: const ['w1'],
        ),
      ]);
      expect(doneBcastSnap.memberByNameOrSession('w1')!.taskDone, isTrue);
      expect(doneBcastSnap.edges.where((e) => e.viaAllCount > 0), isEmpty);
    });

    test('unread excludes killed members, peer spawn briefs, own posts, and does not inflate lastReadSeq by lastPostSeq', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final events = [
        OrchestratorEvent(
          seq: 1,
          ts: t0,
          type: OrchestratorEventType.spawn,
          name: 'w1',
          sessionId: 's1',
          brief: 'Slice 1',
        ),
        // Private spawn brief for w2 must NOT count as unread for w1.
        OrchestratorEvent(
          seq: 2,
          ts: t0.add(const Duration(seconds: 1)),
          type: OrchestratorEventType.spawn,
          name: 'w2',
          sessionId: 's2',
          brief: 'Slice 2',
        ),
        // Peer post from w2 to w1.
        OrchestratorEvent(
          seq: 3,
          ts: t0.add(const Duration(seconds: 2)),
          type: OrchestratorEventType.post,
          from: 'w2',
          text: '@w1 schema changed',
          mentions: const ['w1'],
        ),
        // w1 posts #4 without having read #3.
        OrchestratorEvent(
          seq: 4,
          ts: t0.add(const Duration(seconds: 3)),
          type: OrchestratorEventType.post,
          from: 'w1',
          text: '@指挥官 progress',
          mentions: const ['指挥官'],
        ),
        // Kill w2, then post #6 afterwards.
        OrchestratorEvent(
          seq: 5,
          ts: t0.add(const Duration(seconds: 4)),
          type: OrchestratorEventType.kill,
          name: 'w2',
        ),
        OrchestratorEvent(
          seq: 6,
          ts: t0.add(const Duration(seconds: 5)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@all wrap up',
          isAll: true,
        ),
      ];

      final snap = foldOrchestratorBoard(
        events,
        probeMember: (name, sid) => name == 'w1'
            ? const OrchestratorLiveProbe(isOpen: true, isStreaming: false)
            : OrchestratorLiveProbe.empty,
        lastReadSeq: const {'w1': 1, 'w2': 2},
      );
      final w1 = snap.memberByNameOrSession('w1')!;
      final w2 = snap.memberByNameOrSession('w2')!;

      // Live w1's real lastReadSeq stays 1 (not 4), unread counts #3 and #6 (NOT #2 spawn brief, NOT #4 own post).
      expect(w1.lastReadSeq, 1);
      expect(w1.lastPostSeq, 4);
      expect(w1.unreadCount, 2);

      // Stopped w1 ignores legacy non-targeted @all (#6), counting only direct @w1 (#3).
      final stoppedSnap = foldOrchestratorBoard(
        events,
        lastReadSeq: const {'w1': 1, 'w2': 2},
      );
      expect(stoppedSnap.memberByNameOrSession('w1')!.unreadCount, 1);

      // Persisted broadcastTargets excluding w1 never count as unread even while live.
      final excludedSnap = foldOrchestratorBoard(
        [
          ...events.take(5),
          OrchestratorEvent(
            seq: 6,
            ts: t0.add(const Duration(seconds: 5)),
            type: OrchestratorEventType.post,
            from: orchestratorCoordinatorName,
            text: '@all wrap up',
            isAll: true,
            broadcastTargets: const [],
          ),
        ],
        probeMember: (name, sid) => name == 'w1'
            ? const OrchestratorLiveProbe(isOpen: true, isStreaming: false)
            : OrchestratorLiveProbe.empty,
        lastReadSeq: const {'w1': 1, 'w2': 2},
      );
      expect(excludedSnap.memberByNameOrSession('w1')!.unreadCount, 1);

      // Killed member ALWAYS has unreadCount == 0.
      expect(w2.status, OrchestratorLiveStatus.killed);
      expect(w2.unreadCount, 0);
    });

    test('coordinator [done] with @mention and resume with steering text reset taskDone, while close and killed-only mentions are excluded from unread', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final events = [
        OrchestratorEvent(
          seq: 1,
          ts: t0,
          type: OrchestratorEventType.spawn,
          name: 'w1',
          sessionId: 's1',
          filesOwned: const ['lib/a.dart'],
          brief: 'task 1',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: t0.add(const Duration(seconds: 1)),
          type: OrchestratorEventType.spawn,
          name: 'w2',
          sessionId: 's2',
          brief: 'task 2',
        ),
        OrchestratorEvent(
          seq: 3,
          ts: t0.add(const Duration(seconds: 2)),
          type: OrchestratorEventType.kill,
          name: 'w2',
        ),
        OrchestratorEvent(
          seq: 4,
          ts: t0.add(const Duration(seconds: 3)),
          type: OrchestratorEventType.post,
          from: 'w1',
          text: '@指挥官 [done] finished',
          mentions: const [orchestratorCoordinatorName],
          isDone: true,
        ),
        // Coordinator posts [done] WITH @w1 -> wakes w1, so taskDone must reset.
        OrchestratorEvent(
          seq: 5,
          ts: t0.add(const Duration(seconds: 4)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '[done] @w1 one more tweak',
          mentions: const ['w1'],
          isDone: true,
        ),
      ];

      final afterCoordDoneMention = foldOrchestratorBoard(events);
      final w1Reopened = afterCoordDoneMention.memberByNameOrSession('w1')!;
      expect(w1Reopened.taskDone, isFalse);
      expect(w1Reopened.holdsWriteLock, isTrue);

      // Mark w1 done again, then resume w1 with steering text -> taskDone resets.
      final withSteeredResume = [
        ...events,
        OrchestratorEvent(
          seq: 6,
          ts: t0.add(const Duration(seconds: 5)),
          type: OrchestratorEventType.post,
          from: 'w1',
          text: '@指挥官 [done] tweaked',
          mentions: const [orchestratorCoordinatorName],
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 7,
          ts: t0.add(const Duration(seconds: 6)),
          type: OrchestratorEventType.resume,
          name: 'w1',
          text: 'follow-up fix',
        ),
      ];
      final afterSteeredResume = foldOrchestratorBoard(withSteeredResume);
      expect(afterSteeredResume.memberByNameOrSession('w1')!.taskDone, isFalse);

      // Post directed exclusively at killed w2 + coordinator closing [done] +
      // close event must NOT inflate w1's unread count.
      final withClosedNoise = [
        ...withSteeredResume,
        OrchestratorEvent(
          seq: 8,
          ts: t0.add(const Duration(seconds: 7)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '@w2 probe killed member',
          mentions: const ['w2'],
        ),
        OrchestratorEvent(
          seq: 9,
          ts: t0.add(const Duration(seconds: 8)),
          type: OrchestratorEventType.post,
          from: orchestratorCoordinatorName,
          text: '[done] all wrapped up',
          isDone: true,
        ),
        OrchestratorEvent(
          seq: 10,
          ts: t0.add(const Duration(seconds: 9)),
          type: OrchestratorEventType.close,
          from: orchestratorCoordinatorName,
          summary: 'Board closed summary',
        ),
      ];
      final afterClose = foldOrchestratorBoard(
        withClosedNoise,
        lastReadSeq: const {'w1': 7},
      );
      expect(afterClose.memberByNameOrSession('w1')!.unreadCount, 0);
    });

    test('fold does not silently drop a live active member on duplicate spawn name collision', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final events = [
        OrchestratorEvent(
          seq: 1,
          ts: t0,
          type: OrchestratorEventType.spawn,
          name: '前端',
          sessionId: 'sid-1',
          brief: 'First frontend',
        ),
        OrchestratorEvent(
          seq: 2,
          ts: t0.add(const Duration(seconds: 1)),
          type: OrchestratorEventType.spawn,
          name: '前端',
          sessionId: 'sid-2',
          brief: 'Second frontend',
        ),
      ];

      final snap = foldOrchestratorBoard(events);
      expect(snap.members, hasLength(2));
      expect(snap.members[0].name, '前端');
      expect(snap.members[0].sessionId, 'sid-1');
      expect(snap.members[1].name, '前端-2');
      expect(snap.members[1].sessionId, 'sid-2');
    });

    test(
      'orchestratorSystemName posts never match members or create graph edges',
      () {
        final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
        final events = [
          OrchestratorEvent(
            seq: 1,
            ts: t0,
            type: OrchestratorEventType.spawn,
            name: orchestratorSystemName,
            sessionId: 'sid-sys',
            brief: 'Hypothetical colliding name',
          ),
          OrchestratorEvent(
            seq: 2,
            ts: t0.add(const Duration(seconds: 1)),
            type: OrchestratorEventType.post,
            from: orchestratorSystemName,
            text: '@指挥官 [error] Worker failed',
            mentions: const [orchestratorCoordinatorName],
          ),
        ];

        final snap = foldOrchestratorBoard(events);
        expect(
          snap.memberByNameOrSession(orchestratorSystemName)!.postsCount,
          0,
        );
        expect(
          snap.edges.any((e) => e.from == orchestratorSystemName),
          isFalse,
        );
        expect(snap.messages, hasLength(2));
        expect(
          isOrchestratorMessageUnreadFor(
            snap.messages.last,
            orchestratorCoordinatorName,
          ),
          isTrue,
        );
        expect(
          isOrchestratorMessageUnreadFor(snap.messages.last, 'worker-a'),
          isFalse,
        );
      },
    );
  });

  group('OrchestratorBoardStore disk mutex & worker IDs', () {
    test(
      'serializes concurrent appends with strictly monotonic seqs',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'baocode-board-test-',
        );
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
        expect(
          appended.map((e) => e.seq).toList()..sort(),
          List.generate(20, (i) => i + 1),
        );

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
      },
    );

    test('coalesces cold-start load and serializes concurrent recordWorkerId / removeWorkerId without dropping entries', () async {
      final storage = _DelayedWorkerIdsStorage(
        initialWorkerIdsJson: jsonEncode({
          'version': 1,
          'ids': ['preexisting-1', 'preexisting-2'],
        }),
      );
      final store = OrchestratorBoardStore(storage: storage);

      // Fire 10 concurrent cold-start recordWorkerId calls plus loadWorkerIds.
      await Future.wait([
        store.loadWorkerIds(),
        for (var i = 0; i < 10; i++) store.recordWorkerId('concurrent-$i'),
      ]);

      // Cold start must coalesce into a single storage readRaw call.
      expect(storage.readRawCalls, 1);

      // Every pre-existing and newly recorded ID must survive in both cache and storage.
      final expected = {
        'preexisting-1',
        'preexisting-2',
        for (var i = 0; i < 10; i++) 'concurrent-$i',
      };
      expect(await store.loadWorkerIds(), expected);
      final persisted =
          (jsonDecode(storage._persisted!) as Map)['ids'] as List<Object?>;
      expect(persisted.toSet(), expected);

      // Concurrent removeWorkerId + recordWorkerId serialize cleanly.
      await Future.wait([
        store.removeWorkerId('preexisting-1'),
        store.recordWorkerId('added-after'),
        store.removeWorkerId('concurrent-0'),
      ]);
      final finalIds = await store.loadWorkerIds();
      expect(finalIds, contains('added-after'));
      expect(finalIds, contains('preexisting-2'));
      expect(finalIds, isNot(contains('preexisting-1')));
      expect(finalIds, isNot(contains('concurrent-0')));
    });

    test('readSessionMode / writeSessionMode persist unified mode without touching board JSONL and read legacy enabled format', () async {
      final storage = MemoryOrchestratorBoardStorage();
      final store = OrchestratorBoardStore(storage: storage);

      expect(await store.readSessionMode('sess-mode-1'), isNull);

      for (final mode in ['agent', 'ask', 'plan', orchestratorModeId]) {
        await store.writeSessionMode('sess-mode-1', mode);
        expect(await store.readSessionMode('sess-mode-1'), mode);
        expect(await store.readEvents('sess-mode-1'), isEmpty);
      }

      // Backward-compatible with legacy `{ "enabled": bool }` files.
      await storage.writeRaw(
        'sess-legacy-on.board.mode.json',
        jsonEncode({'version': 1, 'enabled': true}),
      );
      expect(await store.readSessionMode('sess-legacy-on'), orchestratorModeId);
      await storage.writeRaw(
        'sess-legacy-off.board.mode.json',
        jsonEncode({'version': 1, 'enabled': false}),
      );
      expect(await store.readSessionMode('sess-legacy-off'), 'agent');

      // Corrupted file returns null safely (falls back to legacy behavior).
      await storage.writeRaw('sess-corrupt.board.mode.json', '{not json');
      expect(await store.readSessionMode('sess-corrupt'), isNull);
    });
  });
}
