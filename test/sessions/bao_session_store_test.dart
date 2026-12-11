import 'dart:convert';
import 'dart:io';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/handoff_export.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/sessions/bao_project_store.dart';
import 'package:baocode/sessions/bao_session_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('DataDirectory session & project asset entries', () {
    test('exposes sessionsDir, projectsFile, and includes both in items', () {
      const dir = DataDirectory('/tmp/baocode-assets-test');
      expect(dir.sessionsDir, p.join('/tmp/baocode-assets-test', 'sessions'));
      expect(
        dir.projectsFile,
        p.join('/tmp/baocode-assets-test', 'projects.json'),
      );
      expect(DataDirectory.items, containsAll(['sessions', 'projects.json']));
    });
  });

  group('BaoProjectStore', () {
    late Directory tempDir;
    late DataDirectory dataDir;
    late DateTime clock;

    DateTime tick([Duration step = const Duration(seconds: 10)]) {
      clock = clock.add(step);
      return clock;
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bao_project_store_');
      dataDir = DataDirectory(tempDir.path);
      clock = DateTime.utc(2026, 12, 10, 8, 0, 0);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('supports full CRUD, local + SSH paths, archive, touch, and reload',
        () async {
      final store = BaoProjectStore(dataDirectory: dataDir, now: tick);

      expect(await store.list(), isEmpty);
      expect(await store.findById('missing'), isNull);
      expect(await store.findByCwd('/nonexistent'), isNull);

      final local = BaoProjectAsset.create(
        id: 'proj-local',
        name: 'BaoCode App',
        cwd: '/Users/dev/baocode/',
        workspaceFolders: const ['/Users/dev/baocode/', '/Users/dev/shared/'],
        icon: 'rocket',
        now: DateTime.utc(2026, 12, 10, 8, 0, 1),
      );
      final remote = BaoProjectAsset.create(
        id: 'proj-ssh',
        name: 'Remote Worker',
        cwd: 'ssh://gpu-box/srv/models/trainer/',
        icon: 'cloud',
        now: DateTime.utc(2026, 12, 10, 8, 0, 2),
      );

      final savedLocal = await store.upsert(local);
      final savedRemote = await store.upsert(remote);

      expect(savedLocal.cwd, '/Users/dev/baocode');
      expect(savedLocal.workspaceFolders, [
        '/Users/dev/baocode',
        '/Users/dev/shared',
      ]);
      expect(savedLocal.isRemote, isFalse);
      expect(savedLocal.hostId, isNull);

      expect(savedRemote.cwd, 'ssh://gpu-box/srv/models/trainer');
      expect(savedRemote.isRemote, isTrue);
      expect(savedRemote.hostId, 'gpu-box');
      expect(savedRemote.effectiveHostId, 'gpu-box');

      // Ordered by updatedAt descending (remote newer than local).
      expect((await store.list()).map((e) => e.id), [
        'proj-ssh',
        'proj-local',
      ]);

      // findById and normalized findByCwd (with trailing slash).
      expect(await store.findById('proj-local'), savedLocal);
      expect(
        (await store.findByCwd('/Users/dev/baocode/'))?.id,
        'proj-local',
      );
      expect(
        (await store.findByCwd('ssh://gpu-box/srv/models/trainer/'))?.id,
        'proj-ssh',
      );

      // Touching proj-local promotes it to top of list().
      final touched = await store.touch(
        'proj-local',
        at: DateTime.utc(2026, 12, 10, 9, 0, 0),
      );
      expect(touched, isNotNull);
      expect(touched!.updatedAt, DateTime.utc(2026, 12, 10, 9, 0, 0));
      expect((await store.list()).map((e) => e.id), [
        'proj-local',
        'proj-ssh',
      ]);

      // Archiving hides from default list() but keeps in findById & includeArchived.
      final archived = await store.archive('proj-ssh');
      expect(archived?.archived, isTrue);
      expect((await store.list()).map((e) => e.id), ['proj-local']);
      expect(
        (await store.list(includeArchived: true)).map((e) => e.id),
        containsAll(['proj-local', 'proj-ssh']),
      );
      expect((await store.findById('proj-ssh'))?.archived, isTrue);

      // Restart persistence: fresh BaoProjectStore reads back exact state
      // with zero stray temporary files left behind.
      final leftovers = tempDir
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);

      final reloaded = BaoProjectStore(dataDirectory: dataDir, now: tick);
      expect((await reloaded.list()).map((e) => e.id), ['proj-local']);
      final reloadedRemote = await reloaded.findById('proj-ssh');
      expect(reloadedRemote, isNotNull);
      expect(reloadedRemote!.cwd, 'ssh://gpu-box/srv/models/trainer');
      expect(reloadedRemote.archived, isTrue);

      // Unarchive and then remove.
      final restored = await reloaded.archive('proj-ssh', archived: false);
      expect(restored?.archived, isFalse);
      expect((await reloaded.list()).length, 2);

      expect(await reloaded.remove('proj-ssh'), isTrue);
      expect(await reloaded.remove('proj-ssh'), isFalse);
      expect(await reloaded.findById('proj-ssh'), isNull);
      expect((await reloaded.list()).map((e) => e.id), ['proj-local']);
    });

    test('ensureForCwd reuses existing active project for normalized cwd',
        () async {
      final store = BaoProjectStore(dataDirectory: dataDir, now: tick);
      final first = await store.ensureForCwd(
        cwd: 'ssh://devbox/home/alice/repo/',
        name: 'Alice Repo',
      );
      final second = await store.ensureForCwd(
        cwd: 'ssh://devbox/home/alice/repo',
      );
      expect(second.id, first.id);
      expect(second.name, 'Alice Repo');
      expect((await store.list()).length, 1);
    });
  });

  group('BaoSessionStore', () {
    late Directory tempDir;
    late DataDirectory dataDir;
    late DateTime clock;

    DateTime tick() {
      clock = clock.add(const Duration(seconds: 5));
      return clock;
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bao_session_store_');
      dataDir = DataDirectory(tempDir.path);
      clock = DateTime.utc(2026, 12, 10, 10, 0, 0);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'persists session creation, entries, kernelSessionRefs, switches, '
      'rename, listing, delete, and survives restart + index rebuild',
      () async {
        final store = BaoSessionStore(dataDirectory: dataDir, now: tick);

        final s1 = await store.createSession(
          projectId: 'proj-alpha',
          kernelId: 'claude-code',
          title: 'Initial Auth Work',
          sessionId: 'sess-alpha-1',
        );
        final s2 = await store.createSession(
          projectId: 'proj-beta',
          kernelId: 'antigravity-acp',
          title: 'Beta Pipeline',
          sessionId: 'sess-beta-1',
        );

        // Verify JSONL file lives at <data>/sessions/<projectId>/<sessionId>.jsonl
        final expectedPath = p.join(
          dataDir.sessionsDir,
          'proj-alpha',
          'sess-alpha-1.jsonl',
        );
        expect(File(expectedPath).existsSync(), isTrue);
        expect(File(store.indexFilePath).existsSync(), isTrue);
        expect(s1.activeKernelId, 'claude-code');
        expect(s2.projectId, 'proj-beta');

        // Map per-kernel external session IDs for in-place same-kernel resume.
        final afterCcRef = await store.setKernelSessionRef(
          s1.sessionId,
          'claude-code',
          'cc_external_001',
        );
        expect(afterCcRef.kernelSessionRefs, {'claude-code': 'cc_external_001'});

        // Single append + atomic batch append across all IR entry types.
        await store.appendEntry(
          s1.sessionId,
          const UserMessageEntry(text: 'Implement JWT rotation'),
        );
        await store.appendEntries(s1.sessionId, const [
          ThinkingSummaryEntry(
            summary: 'Check token expiry and refresh locking.',
            tokens: 420,
            seconds: 3,
          ),
          ToolCallEntry(
            toolName: 'read',
            callId: 'call_read_1',
            kind: 'read',
            input: {'path': 'lib/auth/jwt.dart'},
            output: 'class JwtService {}',
          ),
          FileChangeEntry(
            path: 'lib/auth/jwt.dart',
            operation: 'modified',
            added: 24,
            removed: 6,
            summary: 'Added rotating refresh tokens',
            diff: '+Future<String> rotateToken() async {}',
          ),
          AssistantTextEntry(
            text: 'Implemented rotating refresh tokens in lib/auth/jwt.dart.',
            model: 'claude-sonnet-4-6',
            finalReply: true,
          ),
        ]);

        // Record kernel switch -> Antigravity ACP and attach its external ref.
        final sw = await store.recordKernelSwitch(
          s1.sessionId,
          fromKernel: 'claude-code',
          toKernel: 'antigravity-acp',
          fromName: 'Claude Code',
          toName: 'Antigravity ACP',
        );
        expect(sw.fromKernel, 'claude-code');
        expect(sw.toKernel, 'antigravity-acp');
        expect(sw.fromName, 'Claude Code');
        expect(sw.toName, 'Antigravity ACP');

        final afterAcpRef = await store.setKernelSessionRef(
          s1.sessionId,
          'antigravity-acp',
          'acp_external_002',
        );
        expect(afterAcpRef.kernelSessionRefs, {
          'claude-code': 'cc_external_001',
          'antigravity-acp': 'acp_external_002',
        });
        expect(afterAcpRef.activeKernelId, 'antigravity-acp');

        // Rename session.
        final renamed = await store.renameSession(
          s1.sessionId,
          'Auth JWT Rotation',
        );
        expect(renamed?.title, 'Auth JWT Rotation');

        // Simulate app restart with a brand new BaoSessionStore instance.
        final restarted = BaoSessionStore(dataDirectory: dataDir, now: tick);
        final loaded = await restarted.loadSession(s1.sessionId);
        expect(loaded, isNotNull);
        expect(loaded!.meta.title, 'Auth JWT Rotation');
        expect(loaded.meta.activeKernelId, 'antigravity-acp');
        expect(loaded.meta.kernelSessionRefs, {
          'claude-code': 'cc_external_001',
          'antigravity-acp': 'acp_external_002',
        });
        expect(loaded.meta.entryCount, 6);
        expect(loaded.entries.length, 6);
        expect(loaded.entries[0], isA<UserMessageEntry>());
        expect(loaded.entries[1], isA<ThinkingSummaryEntry>());
        expect(loaded.entries[2], isA<ToolCallEntry>());
        expect(loaded.entries[3], isA<FileChangeEntry>());
        expect(loaded.entries[4], isA<AssistantTextEntry>());
        expect(loaded.entries[5], isA<KernelSwitchEntry>());
        expect(loaded.entries[0].kernelId, 'claude-code');
        expect(loaded.entries[5].kernelId, 'antigravity-acp');

        // Listing with projectId filter and sorting.
        final allByTitle = await restarted.listSessions(
          sort: BaoSessionSort.titleAsc,
        );
        expect(allByTitle.map((m) => m.sessionId), [
          'sess-alpha-1',
          'sess-beta-1',
        ]);
        final alphaOnly = await restarted.listSessions(projectId: 'proj-alpha');
        expect(alphaOnly.map((m) => m.sessionId), ['sess-alpha-1']);

        // Self-healing: delete index.json and verify full recovery from JSONL.
        await File(restarted.indexFilePath).delete();
        expect(File(restarted.indexFilePath).existsSync(), isFalse);

        final recoveredStore = BaoSessionStore(
          dataDirectory: dataDir,
          now: tick,
        );
        final recoveredList = await recoveredStore.listSessions();
        expect(recoveredList.length, 2);
        final recoveredAlpha = await recoveredStore.loadSession(s1.sessionId);
        expect(recoveredAlpha, isNotNull);
        expect(recoveredAlpha!.title, 'Auth JWT Rotation');
        expect(recoveredAlpha.activeKernelId, 'antigravity-acp');
        expect(recoveredAlpha.kernelSessionRefs, {
          'claude-code': 'cc_external_001',
          'antigravity-acp': 'acp_external_002',
        });
        expect(recoveredAlpha.entries.length, 6);

        final rebuiltCount = await recoveredStore.rebuildIndex();
        expect(rebuiltCount, 2);
        expect(File(recoveredStore.indexFilePath).existsSync(), isTrue);

        // Removing an external session ref by passing empty string.
        final pruned = await recoveredStore.setKernelSessionRef(
          s1.sessionId,
          'claude-code',
          '',
        );
        expect(pruned.kernelSessionRefs, {
          'antigravity-acp': 'acp_external_002',
        });

        // Deleting session removes JSONL and index entry.
        expect(await recoveredStore.deleteSession(s2.sessionId), isTrue);
        expect(await recoveredStore.deleteSession(s2.sessionId), isFalse);
        expect(await recoveredStore.loadSession(s2.sessionId), isNull);
        expect((await recoveredStore.listSessions()).map((m) => m.sessionId), [
          s1.sessionId,
        ]);
      },
    );

    test('rejects path traversal in projectId and sessionId', () async {
      final store = BaoSessionStore(dataDirectory: dataDir, now: tick);
      expect(
        () => store.createSession(
          projectId: '../escape',
          kernelId: 'claude-code',
        ),
        throwsArgumentError,
      );
      expect(
        () => store.createSession(
          projectId: 'proj-ok',
          kernelId: 'claude-code',
          sessionId: 'bad/id',
        ),
        throwsArgumentError,
      );
    });

    test(
      'exportHandoffMarkdown renders 3-stage CC -> ACP -> Codex continuous '
      'flow with tools, diffs, switches, and enforces maxChars budget',
      () async {
        final store = BaoSessionStore(dataDirectory: dataDir, now: tick);
        final meta = await store.createSession(
          projectId: 'proj-multi-kernel',
          kernelId: 'claude-code',
          title: 'Multi-Kernel Migration',
          sessionId: 'sess-cc-acp-codex',
        );

        // Stage 1: Claude Code
        await store.setKernelSessionRef(
          meta.sessionId,
          'claude-code',
          'cc_session_101',
        );
        await store.appendEntries(meta.sessionId, const [
          UserMessageEntry(
            text: '<system-reminder>ephemeral note</system-reminder>\n'
                'Audit the storage layer and decouple from ~/.claude.',
          ),
          ThinkingSummaryEntry(
            summary: 'Private reasoning that must stay hidden by default.',
          ),
          ToolCallEntry(
            toolName: 'grep',
            callId: 'tc_cc_1',
            input: {'pattern': 'ClaudeStorage', 'path': 'lib/'},
            output: 'lib/kernel/handoff_export.dart:7',
          ),
          FileChangeEntry(
            path: 'lib/sessions/bao_session_store.dart',
            operation: 'created',
            added: 120,
            removed: 0,
            summary: 'Introduced BaoCode-owned session ledger',
            diff: '+class BaoSessionStore {}',
          ),
          AssistantTextEntry(
            text: 'Created BaoSessionStore to replace external CLI storage.',
            model: 'claude-sonnet-4-6',
          ),
        ]);

        // Switch 1: Claude Code -> Antigravity ACP
        await store.recordKernelSwitch(
          meta.sessionId,
          fromKernel: 'claude-code',
          toKernel: 'antigravity-acp',
          fromName: 'Claude Code',
          toName: 'Antigravity ACP',
        );
        await store.setKernelSessionRef(
          meta.sessionId,
          'antigravity-acp',
          'acp_session_202',
        );

        // Stage 2: Antigravity ACP
        await store.appendEntries(meta.sessionId, const [
          UserMessageEntry(text: 'Wire handoff export and run unit tests.'),
          ToolCallEntry(
            toolName: 'bash',
            callId: 'tc_acp_1',
            input: {'command': 'flutter test test/sessions/'},
            output: 'FAILED: missing edge case test',
            isError: true,
            status: 'failed',
          ),
          ToolCallEntry(
            toolName: 'bash',
            callId: 'tc_acp_2',
            input: {'command': 'flutter test test/sessions/'},
            output: 'All tests passed!',
          ),
          AssistantTextEntry(
            text: 'Wired BaoSessionStore into handoff_export.dart and all tests pass.',
            model: 'gemini-3-pro',
          ),
        ]);

        // Switch 2: Antigravity ACP -> Codex
        await store.recordKernelSwitch(
          meta.sessionId,
          fromKernel: 'antigravity-acp',
          toKernel: 'codex',
          fromName: 'Antigravity ACP',
          toName: 'Codex',
        );
        await store.setKernelSessionRef(
          meta.sessionId,
          'codex',
          'codex_session_303',
        );

        // Stage 3: Codex
        await store.appendEntries(meta.sessionId, const [
          UserMessageEntry(text: 'Do a final security review of path handling.'),
          AssistantTextEntry(
            text: 'Verified path traversal guards and atomic writes; ready to ship.',
            model: 'gpt-5-codex',
            finalReply: true,
          ),
        ]);

        // Verify all 3 kernel refs are tracked independently on the same session.
        final loaded = await store.loadSession(meta.sessionId);
        expect(loaded!.kernelSessionRefs, {
          'claude-code': 'cc_session_101',
          'antigravity-acp': 'acp_session_202',
          'codex': 'codex_session_303',
        });
        expect(loaded.activeKernelId, 'codex');

        // Export full handoff Markdown.
        final markdown = await store.exportHandoffMarkdown(meta.sessionId);
        expect(markdown, isNotNull);
        expect(markdown, contains('# Conversation Handoff Transcript'));
        expect(markdown, contains('- Session: `sess-cc-acp-codex`'));
        expect(markdown, contains('- Title: Multi-Kernel Migration'));
        expect(markdown, contains('- Active Kernel: `codex`'));
        expect(
          markdown,
          contains(
            '- Kernel Trail: `claude-code` -> `antigravity-acp` -> `codex`',
          ),
        );

        // System reminders and thinking summaries excluded by default.
        expect(markdown, isNot(contains('ephemeral note')));
        expect(
          markdown,
          isNot(contains('Private reasoning that must stay hidden')),
        );

        // All 3 stages, tool calls, error tag, file changes, and switches appear in order.
        final ccTurn = markdown!.indexOf(
          'Audit the storage layer and decouple from ~/.claude.',
        );
        final ccTool = markdown.indexOf('### Tool Call: grep (tc_cc_1)');
        final ccDiff = markdown.indexOf(
          '### File Change (created): lib/sessions/bao_session_store.dart (+120 -0)',
        );
        final sw1 = markdown.indexOf(
          '> Switched kernel from Claude Code (claude-code) to Antigravity ACP (antigravity-acp).',
        );
        final acpErr = markdown.indexOf(
          '### Tool Result: bash (tc_acp_1) [ERROR]',
        );
        final acpReply = markdown.indexOf(
          '## [4] Assistant [antigravity-acp / gemini-3-pro]',
        );
        final sw2 = markdown.indexOf(
          '> Switched kernel from Antigravity ACP (antigravity-acp) to Codex (codex).',
        );
        final codexReply = markdown.indexOf(
          '## [6] Assistant [codex / gpt-5-codex]',
        );

        expect(ccTurn, greaterThan(0));
        expect(ccTool, greaterThan(ccTurn));
        expect(ccDiff, greaterThan(ccTool));
        expect(sw1, greaterThan(ccDiff));
        expect(acpErr, greaterThan(sw1));
        expect(acpReply, greaterThan(acpErr));
        expect(sw2, greaterThan(acpReply));
        expect(codexReply, greaterThan(sw2));

        // Optional includeThinking flag renders thinking summary when requested.
        final withThinking = await store.exportHandoffMarkdown(
          meta.sessionId,
          includeThinking: true,
        );
        expect(
          withThinking,
          contains('Private reasoning that must stay hidden by default.'),
        );

        // Tight maxChars budget: compacts tools first, never exceeds maxChars,
        // and preserves the latest Codex conclusion.
        final tight = await store.exportHandoffMarkdown(
          meta.sessionId,
          maxChars: 900,
        );
        expect(tight, isNotNull);
        expect(tight!.length, lessThanOrEqualTo(900));
        expect(
          tight,
          contains('Verified path traversal guards and atomic writes; ready to ship.'),
        );

        // Extreme small budget still respects length invariant cleanly.
        final tiny = await store.exportHandoffMarkdown(
          meta.sessionId,
          maxChars: 80,
        );
        expect(tiny, isNotNull);
        expect(tiny!.length, lessThanOrEqualTo(80));
      },
    );
  });

  group('handoff_export.dart asset-store priority', () {
    late Directory tempDir;
    late BaoSessionStore sessionStore;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bao_handoff_export_');
      sessionStore = BaoSessionStore(
        sessionsDir: p.join(tempDir.path, 'sessions'),
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<File> writeLegacyClaudeJsonl(String name, String text) async {
      final file = File(p.join(tempDir.path, '$name.jsonl'));
      await file.writeAsString(
        [
          jsonEncode({
            'type': 'user',
            'uuid': 'u1',
            'parentUuid': null,
            'message': {'role': 'user', 'content': text},
          }),
          jsonEncode({
            'type': 'assistant',
            'uuid': 'a1',
            'parentUuid': 'u1',
            'message': {
              'role': 'assistant',
              'model': 'claude-sonnet-4-6',
              'content': [
                {'type': 'text', 'text': 'Legacy JSONL answer: $text'},
              ],
            },
          }),
        ].join('\n'),
      );
      return file;
    }

    test(
      'exportHandoffFromAssetStore and buildKernelHandoffMarkdown prefer '
      'BaoSessionStore over Transcript and legacy CC JSONL',
      () async {
        final legacyFile = await writeLegacyClaudeJsonl(
          'sess-priority',
          'from-legacy-cc-jsonl',
        );

        await sessionStore.createSession(
          projectId: 'proj-1',
          kernelId: 'claude-code',
          title: 'Platform Owned',
          sessionId: 'sess-priority',
        );
        await sessionStore.appendEntries('sess-priority', const [
          UserMessageEntry(text: 'from-bao-asset-store'),
          AssistantTextEntry(text: 'platform-ledger-reply'),
        ]);

        final transcript = Transcript()
          ..apply(
            const ItemUpserted(
              1,
              'u1',
              UserMessageItem(text: 'from-memory-transcript'),
            ),
          );

        final resume = SessionRecord(
          id: 'sess-priority',
          title: 'Legacy',
          updatedAt: DateTime.utc(2026, 12, 10),
          cwd: tempDir.path,
          path: legacyFile.path,
        );

        final fromAssetEntry = await exportHandoffFromAssetStore(
          sessionId: 'sess-priority',
          sessionStore: sessionStore,
          transcript: transcript,
          cwd: tempDir.path,
          resume: resume,
          allowLegacyClaudeJsonlFallback: true,
        );
        expect(fromAssetEntry, contains('from-bao-asset-store'));
        expect(fromAssetEntry, contains('platform-ledger-reply'));
        expect(fromAssetEntry, isNot(contains('from-memory-transcript')));
        expect(fromAssetEntry, isNot(contains('from-legacy-cc-jsonl')));

        final fromBuild = await buildKernelHandoffMarkdown(
          transcript: transcript,
          cwd: tempDir.path,
          sessionId: 'sess-priority',
          resume: resume,
          preferClaudeJsonl: true,
          sessionStore: sessionStore,
        );
        expect(fromBuild, contains('from-bao-asset-store'));
        expect(fromBuild, isNot(contains('from-legacy-cc-jsonl')));
      },
    );

    test(
      'exportHandoffFromAssetStore falls back to Transcript, and only reads '
      'legacy CC JSONL when no ledger or transcript exists and allowed',
      () async {
        final legacyFile = await writeLegacyClaudeJsonl(
          'sess-legacy-only',
          'legacy-only-prompt',
        );
        final resume = SessionRecord(
          id: 'sess-legacy-only',
          title: 'Legacy Only',
          updatedAt: DateTime.utc(2026, 12, 10),
          cwd: tempDir.path,
          path: legacyFile.path,
        );

        // When no platform ledger exists, in-memory Transcript wins over legacy JSONL.
        final transcript = Transcript()
          ..apply(
            const ItemUpserted(
              1,
              'u1',
              UserMessageItem(text: 'live-memory-turn'),
            ),
          )
          ..apply(
            const ItemUpserted(
              2,
              'a1',
              AssistantTextItem('live-memory-reply'),
            ),
          );

        final fromMemory = await exportHandoffFromAssetStore(
          sessionId: 'sess-legacy-only',
          sessionStore: sessionStore,
          transcript: transcript,
          cwd: tempDir.path,
          resume: resume,
          allowLegacyClaudeJsonlFallback: true,
        );
        expect(fromMemory, contains('live-memory-turn'));
        expect(fromMemory, isNot(contains('legacy-only-prompt')));

        // When neither ledger nor transcript has content:
        // - fallback disabled -> null (zero ~/.claude access)
        final blockedLegacy = await exportHandoffFromAssetStore(
          sessionId: 'sess-legacy-only',
          sessionStore: sessionStore,
          transcript: Transcript(),
          cwd: tempDir.path,
          resume: resume,
          allowLegacyClaudeJsonlFallback: false,
        );
        expect(blockedLegacy, isNull);

        // - fallback explicitly enabled -> reads legacy CC JSONL
        final allowedLegacy = await exportHandoffFromAssetStore(
          sessionId: 'sess-legacy-only',
          sessionStore: sessionStore,
          transcript: Transcript(),
          cwd: tempDir.path,
          resume: resume,
          allowLegacyClaudeJsonlFallback: true,
        );
        expect(allowedLegacy, contains('legacy-only-prompt'));
        expect(allowedLegacy, contains('Legacy JSONL answer: legacy-only-prompt'));
      },
    );
  });
}
