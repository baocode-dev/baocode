import 'dart:convert';
import 'dart:io';

import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('SchedulerFile path detection & allocation', () {
    test('isSchedulerPath and isBoardPath validate schedulers/ paths accurately', () {
      expect(
        SchedulerFile.isSchedulerPath('/data/state/schedulers/abc123.scheduler'),
        isTrue,
      );
      expect(
        SchedulerFile.isSchedulerPath(
          r'C:\Users\dev\AppData\baocode\state\schedulers\run_99.scheduler',
        ),
        isTrue,
      );
      expect(
        SchedulerFile.isSchedulerPath('/tmp/other/abc123.scheduler'),
        isFalse,
      );
      expect(
        SchedulerFile.isSchedulerPath('/data/state/schedulers/.scheduler'),
        isFalse,
      );
      expect(
        SchedulerFile.isSchedulerPath('/data/state/schedulers/abc123.json'),
        isFalse,
      );
      expect(
        SchedulerFile.isBoardPath('/data/state/schedulers/abc123.board.md'),
        isTrue,
      );
      expect(
        SchedulerFile.boardPathFor('/data/state/schedulers/abc123.scheduler'),
        '/data/state/schedulers/abc123.board.md',
      );
    });

    test('uses in-memory storage under FLUTTER_TEST by default and allocates unique pairs', () {
      final sf = SchedulerFile();
      expect(sf.storage, isA<MemorySchedulerFileStorage>());
      final pair1 = sf.allocatePaths();
      final pair2 = sf.allocatePaths();

      expect(SchedulerFile.isSchedulerPath(pair1.schedulerPath), isTrue);
      expect(SchedulerFile.isBoardPath(pair1.boardPath), isTrue);
      expect(
        SchedulerFile.boardPathFor(pair1.schedulerPath),
        pair1.boardPath,
      );
      expect(pair1.schedulerPath, isNot(pair2.schedulerPath));
    });
  });

  group('SchedulerFrame parsing, validation, and v2 JSON serialization', () {
    test('parses valid .scheduler JSON, auto-generates omitted ids, normalizes fallback to auto, and strips permission & per-role fallback', () {
      const raw = '''
{
  "version": 1,
  "title": "登录功能研发",
  "leader": {"strategy": "inherit"},
  "fallback": "manual",
  "roles": [
    {
      "name": "后端",
      "stage": "build",
      "agent": "Codex",
      "model": "gpt-5.4-codex",
      "effort": "high",
      "count": "up_to_2",
      "duty": "实现短信频控与认证接口",
      "permission": "write",
      "fallback": "Claude Code / claude-sonnet-4-6"
    },
    {
      "name": "后端",
      "stage": "build",
      "agent": "claude-code",
      "model": "claude-sonnet-4-6",
      "count": "fixed_1",
      "duty": "补齐集成测试"
    },
    {
      "id": "qa_rev",
      "name": "审查",
      "stage": "verify",
      "agent": "Antigravity",
      "model": "gemini-4-neon-high",
      "count": "fixed_1",
      "duty": "只读代码审查与回归验证"
    }
  ],
  "rules": {
    "review_gate": true,
    "isolate_branch": true,
    "max_rejects": 4
  }
}
''';

      final frame = SchedulerFrame.parse(raw);
      expect(frame.version, 1);
      expect(frame.title, '登录功能研发');
      expect(frame.fallback, 'auto');
      expect(frame.roles, hasLength(3));
      expect(frame.roles[0].id, '后端');
      expect(frame.roles[1].id, '后端_2');
      expect(frame.roles[2].id, 'qa_rev');
      expect(frame.roles[0].agentId, 'codex');
      expect(frame.roles[0].countPolicy, OrchestratorCountPolicy.upToTwo);
      expect(frame.roles[2].stage, OrchestratorRoleStage.verify);
      expect(frame.rules.reviewGate, isTrue);
      expect(frame.rules.isolateBranch, isTrue);
      expect(frame.rules.maxRejects, 4);

      // Re-serialize to v2 .scheduler JSON: must NOT contain permission or
      // per-role fallback, and top-level fallback must be "auto".
      final encoded = frame.toJson();
      expect(encoded['fallback'], 'auto');
      final encodedRoles = (encoded['roles'] as List).cast<Map>();
      for (final r in encodedRoles) {
        expect(r.containsKey('permission'), isFalse);
        expect(r.containsKey('fallback'), isFalse);
        expect(r.containsKey('agent'), isTrue);
        expect(r.containsKey('count'), isTrue);
      }
      final rulesMap = encoded['rules'] as Map;
      expect(rulesMap.keys.toSet(), {
        'review_gate',
        'isolate_branch',
        'max_rejects',
      });

      // Round-trip via pretty JSON string stays equal.
      final reparsed = SchedulerFrame.parse(frame.toPrettyJson());
      expect(reparsed, frame);
    });

    test('rejects invalid JSON, missing roles, or unnamed roles with FormatException', () {
      expect(() => SchedulerFrame.parse(''), throwsFormatException);
      expect(() => SchedulerFrame.parse('{bad json'), throwsFormatException);
      expect(() => SchedulerFrame.parse('[]'), throwsFormatException);
      expect(
        () => SchedulerFrame.parse('{"title": "Empty", "roles": []}'),
        throwsFormatException,
      );
      expect(
        () => SchedulerFrame.parse(
          jsonEncode({
            'title': 'Unnamed',
            'roles': [
              {'agent': 'codex', 'model': 'gpt-5.4-codex'},
            ],
          }),
        ),
        throwsFormatException,
      );
    });
  });

  group('Real filesystem atomic write-back, watcher reload, and board mutex', () {
    test('writes atomically, watches external edits, and reloads live state', () async {
      final tempDir = await Directory.systemTemp.createTemp('sched-io-test-');
      addTearDown(() => tempDir.delete(recursive: true));
      final schedDir = p.join(tempDir.path, 'schedulers');

      final sf = SchedulerFile(dirPath: schedDir);
      final pair = sf.allocatePaths();
      expect(SchedulerFile.isSchedulerPath(pair.schedulerPath), isTrue);

      var watchHits = 0;
      final cancel = sf.watchScheduler(pair.schedulerPath, () {
        watchHits++;
      });
      addTearDown(cancel);
      // Let parent directory watcher attach cleanly.
      await Future<void>.delayed(const Duration(milliseconds: 60));

      const initial = SchedulerFrame(
        title: '初始编排',
        roles: [
          OrchestratorRole(
            id: 'be',
            stage: OrchestratorRoleStage.build,
            name: '后端',
            duty: '写 API',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
        ],
      );

      await sf.writeScheduler(pair.schedulerPath, initial);
      expect(File(pair.schedulerPath).existsSync(), isTrue);
      final loaded = await sf.readScheduler(pair.schedulerPath);
      expect(loaded, initial);

      // Simulate external agent Edit directly on disk.
      final edited = initial.copyWith(title: '外部 Edit 更新后');
      await File(pair.schedulerPath).writeAsString(edited.toPrettyJson());
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(watchHits, greaterThan(0));
      final reloaded = await sf.readScheduler(pair.schedulerPath);
      expect(reloaded?.title, '外部 Edit 更新后');
    });

    test('appendBoardEntry formats entries accurately and serializes 20 concurrent writes via mutex without clobbering', () async {
      final tempDir = await Directory.systemTemp.createTemp('board-mutex-test-');
      addTearDown(() => tempDir.delete(recursive: true));
      final schedDir = p.join(tempDir.path, 'schedulers');

      var tick = 0;
      final sf = SchedulerFile(
        dirPath: schedDir,
        clock: () => DateTime(2026, 12, 25, 9, 5, (tick++) % 60),
      );
      final pair = sf.allocatePaths();

      // Fire 20 concurrent writes targeting the same .board.md file.
      final results = await Future.wait([
        for (var i = 1; i <= 20; i++)
          sf.appendBoardEntry(
            boardPath: pair.boardPath,
            authorShortName: i.isEven ? '后端' : '前端',
            section: i % 3 == 0 ? '接口约定' : '进度',
            content: '并发共识条目 #$i',
          ),
      ]);

      final seqs = results.map((e) => e.seq).toList()..sort();
      expect(seqs, [for (var i = 1; i <= 20; i++) i]);

      final rawMarkdown = await File(pair.boardPath).readAsString();
      expect(rawMarkdown, contains('### #1 | 09:05:00 | 前端 | 进度\n并发共识条目 #1'));

      final parsed = await sf.readBoardEntries(pair.boardPath);
      expect(parsed, hasLength(20));
      expect(await sf.boardEntryCount(pair.boardPath), 20);
      expect(parsed.first.seq, 1);
      expect(parsed.last.seq, 20);

      final summary = await sf.recentBoardSummary(pair.boardPath, maxEntries: 6);
      final summaryLines = summary.split('\n');
      expect(summaryLines, hasLength(6));
      expect(summaryLines.first, contains('#15'));
      expect(summaryLines.last, contains('#20'));
    });
  });
}
