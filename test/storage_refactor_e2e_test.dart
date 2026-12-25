@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show AgentPaths, SessionStore;
import 'package:bao_remote/local.dart' show SessionIndexStore;
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_storage_io.dart';
import 'package:baocode/kernel/claude_code/tool_result_tally.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/search/claude_conversation_search.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/usage/ui/conversation_usage_view.dart';
import 'package:baocode/usage/ui/usage_calls.dart';
import 'package:baocode/usage/ui/usage_sections.dart';
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_storage_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'kernel_test.dart' show FakeCli;
import 'remote/remote_harness.dart';

Widget _localizedApp(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  locale: const Locale('zh'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

/// Builds a rich multi-turn session JSONL containing:
/// - pre-compaction turns (must be excluded from post-compaction tool tally),
/// - `compact_boundary`,
/// - a dead rewound branch (must be excluded from branch, search & tally),
/// - large Edit `toolUseResult` carrying redundant `originalFile`/`oldString`/`newString`
///   plus valid `structuredPatch` (must still render diff cards after slimming),
/// - screenshot `tool_result` (must count as 1500 media tokens),
/// - a unique searchable keyword in an early unloaded turn.
List<Map<String, Object?>> _buildRichSessionEntries({
  required String cwd,
  required String earlyKeyword,
  required DateTime baseTime,
  int totalTurns = 16,
  String? syncPluginRemoteId,
}) {
  final lines = <Map<String, Object?>>[];
  String? parent;

  String ts(int sec) =>
      baseTime.add(Duration(seconds: sec)).toUtc().toIso8601String();

  void push(Map<String, Object?> entry) {
    lines.add(entry);
    if (entry['uuid'] case final String id when entry['isSidechain'] != true) {
      parent = id;
    }
  }

  // Turn 0 (before compaction): large Read tool result that must be cleared at compact_boundary.
  push({
    'type': 'user',
    'uuid': 'u0',
    'parentUuid': null,
    'cwd': cwd,
    'timestamp': ts(0),
    'message': {'role': 'user', 'content': 'Turn 0 before compaction'},
  });
  push({
    'type': 'assistant',
    'uuid': 'a0_tu',
    'parentUuid': parent,
    'timestamp': ts(2),
    'message': {
      'id': 'm0_tu',
      'role': 'assistant',
      'content': [
        {
          'type': 'tool_use',
          'id': 'call_pre_compact',
          'name': 'Read',
          'input': {'file_path': '$cwd/old.dart'},
        },
      ],
    },
  });
  push({
    'type': 'user',
    'uuid': 'u0_tr',
    'parentUuid': parent,
    'timestamp': ts(3),
    'message': {
      'role': 'user',
      'content': [
        {
          'type': 'tool_result',
          'tool_use_id': 'call_pre_compact',
          'content': 'p' * 8000,
        },
      ],
    },
  });
  push({
    'type': 'assistant',
    'uuid': 'a0',
    'parentUuid': parent,
    'timestamp': ts(5),
    'message': {
      'id': 'm0',
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'Pre-compaction summary ready.'},
      ],
    },
  });

  // Compaction boundary resets tool result tally.
  push({
    'type': 'system',
    'subtype': 'compact_boundary',
    'uuid': 'cb1',
    'parentUuid': parent,
    'timestamp': ts(10),
  });

  // Dead rewound branch off cb1: must never appear in active branch, search, or tally.
  lines.addAll([
    {
      'type': 'user',
      'uuid': 'u_dead',
      'parentUuid': 'cb1',
      'cwd': cwd,
      'timestamp': ts(11),
      'message': {'role': 'user', 'content': 'DEAD_BRANCH_SECRET_PROMPT'},
    },
    {
      'type': 'assistant',
      'uuid': 'a_dead_tu',
      'parentUuid': 'u_dead',
      'timestamp': ts(12),
      'message': {
        'id': 'm_dead_tu',
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': 'call_dead',
            'name': 'Bash',
            'input': {'command': 'echo dead'},
          },
        ],
      },
    },
    {
      'type': 'user',
      'uuid': 'u_dead_tr',
      'parentUuid': 'a_dead_tu',
      'timestamp': ts(13),
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'call_dead',
            'content': 'd' * 40000,
          },
        ],
      },
    },
  ]);

  // Active turns 1..totalTurns.
  for (var n = 1; n <= totalTurns; n++) {
    final t = 20 + n * 30;
    final extra = n == 2 ? ' $earlyKeyword' : '';
    push({
      'type': 'user',
      'uuid': 'u$n',
      'parentUuid': parent,
      'cwd': cwd,
      'timestamp': ts(t),
      'message': {'role': 'user', 'content': 'Question $n$extra'},
    });

    if (n == 3) {
      // Screenshot tool result (1500 media tokens regardless of base64 length).
      push({
        'type': 'assistant',
        'uuid': 'a${n}_tu',
        'parentUuid': parent,
        'timestamp': ts(t + 2),
        'message': {
          'id': 'm${n}_tu',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call_shot',
              'name': 'Screenshot',
              'input': const <String, Object?>{},
            },
          ],
        },
      });
      push({
        'type': 'user',
        'uuid': 'u${n}_tr',
        'parentUuid': parent,
        'timestamp': ts(t + 3),
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'call_shot',
              'content': [
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': 'image/png',
                    'data': 'A' * 60000,
                  },
                },
              ],
            },
          ],
        },
      });
    } else if (n == totalTurns) {
      // Latest turn includes an Edit with bulky originalFile/oldString/newString
      // and a valid structuredPatch so slimming + CodeDiffItem replay are both tested.
      push({
        'type': 'assistant',
        'uuid': 'a${n}_tu',
        'parentUuid': parent,
        'timestamp': ts(t + 2),
        'message': {
          'id': 'm${n}_tu',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call_edit',
              'name': 'Edit',
              'input': {'file_path': '$cwd/lib/app.dart'},
            },
          ],
        },
      });
      push({
        'type': 'user',
        'uuid': 'u${n}_tr',
        'parentUuid': parent,
        'timestamp': ts(t + 3),
        'toolUseResult': {
          'filePath': '$cwd/lib/app.dart',
          'originalFile': 'orig\n' * 15000,
          'oldString': 'old\n' * 10000,
          'newString': 'new\n' * 10000,
          'structuredPatch': [
            {
              'oldStart': 1,
              'oldLines': 1,
              'newStart': 1,
              'newLines': 1,
              'lines': ['-final x = 1;', '+final x = 2;'],
            },
          ],
        },
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'call_edit',
              'content': 'e' * 400, // 100 tokens
            },
          ],
        },
      });
    }

    push({
      'type': 'assistant',
      'uuid': 'a$n',
      'parentUuid': parent,
      'timestamp': ts(t + 10),
      'message': {
        'id': 'm$n',
        'role': 'assistant',
        'model': 'claude-sonnet-4-6',
        'content': [
          {'type': 'text', 'text': 'Detailed reply for turn $n.$extra'},
        ],
        'usage': {
          'input_tokens': 1000,
          'output_tokens': 200,
          'cache_read_input_tokens': 500,
        },
      },
    });
  }

  if (syncPluginRemoteId != null) {
    lines.add({
      'type': 'kernel-session',
      'kernelId': 'antigravity',
      'remoteSessionId': syncPluginRemoteId,
      'syncedUuid': parent,
    });
  }
  return lines;
}

class _FakePluginKernel
    with KernelEventSource
    implements AgentKernel, RenamesSession {
  _FakePluginKernel(this.context, {required this.onSend});

  final KernelContext context;
  final void Function(_FakePluginKernel kernel, KernelTurn turn) onSend;

  @override
  final KernelDescriptor descriptor = MockKernels.claudeCode;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => context.resume?.id ?? 'fake-plugin-sess';

  @override
  void send(KernelTurn turn) => onSend(this, turn);

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {}

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void rename(String title) {}

  @override
  void dispose() => closeEvents();

  @override
  Future<void> get stopped => Future.value();
}

void main() {
  group('End-to-End: Session & Usage storage refactor', () {
    late Directory temp;
    late DataDirectory prevDataDir;
    late UsageLedger prevLedger;
    late UsagePrices prevPrices;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('baocode_storage_e2e_');
      prevDataDir = DataDirectory.current;
      prevLedger = UsageLedger.current;
      prevPrices = UsagePrices.current;
      DataDirectory.current = DataDirectory(p.join(temp.path, 'data'));
    });

    tearDown(() {
      if (!identical(UsageLedger.current, prevLedger)) {
        UsageLedger.current.dispose();
      }
      UsageLedger.current = prevLedger;
      UsagePrices.current = prevPrices;
      DataDirectory.current = prevDataDir;
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    testWidgets(
      'E2E 1: cold start upgrades legacy caches, renders ChatHistoryView + '
      'turn costs + ConversationUsageView, pages earlier, searches lazily, '
      'and switches sessions smoothly',
      (tester) async {
        tester.view
          ..physicalSize = const Size(1100, 760)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final configDir = p.join(temp.path, 'claude-config');
        final usageDir = p.join(temp.path, 'usage');
        final projDir = p.join(temp.path, 'project');
        Directory(projDir).createSync(recursive: true);
        Directory(usageDir).createSync(recursive: true);

        final baseTime = DateTime(2026, 11, 20, 10, 0, 0);
        final paths = AgentPaths.from({'CLAUDE_CONFIG_DIR': configDir});
        final pathA = paths.sessionFile(projDir, 'sess-a');
        final pathB = paths.sessionFile(projDir, 'sess-b');

        final entriesA = _buildRichSessionEntries(
          cwd: projDir,
          earlyKeyword: 'NEBULA_ANCHOR_ALPHA',
          baseTime: baseTime,
          totalTurns: 16,
        );
        final entriesB = _buildRichSessionEntries(
          cwd: projDir,
          earlyKeyword: 'PULSAR_ANCHOR_BETA',
          baseTime: baseTime.add(const Duration(hours: 2)),
          totalTurns: 12,
        );

        File(pathA)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('${entriesA.map(jsonEncode).join('\n')}\n');
        File(pathB)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('${entriesB.map(jsonEncode).join('\n')}\n');

        // Seed a legacy v2 `.idx.gz` file to confirm automatic upgrade & cleanup.
        final store = SessionIndexStore(cacheDir: ClaudeStorage.indexCacheDir);
        final idxPathA = store.indexFilePath(pathA)!;
        final legacyGzA = File(
          '${idxPathA.substring(0, idxPathA.length - 4)}.idx.gz',
        )..parent.createSync(recursive: true);
        legacyGzA.writeAsBytesSync([0x1f, 0x8b, 0x08, 0x00]);

        // Seed legacy multi-session day Usage JSONL (NO `sessions/` dir yet).
        final shape = UsageShape(
          tools: {'Read': 250, 'Edit': 180},
          skills: {'perf-check': 90},
        );
        final dayLines = <String>[shape.encode()];
        // Turn 16 in sess-a starts at baseTime + 20 + 16*30 = +500s.
        for (var n = 1; n <= 16; n++) {
          final t = baseTime.add(Duration(seconds: 20 + n * 30 + 3));
          dayLines.add(
            UsageCall(
              at: t,
              duration: const Duration(milliseconds: 500),
              status: 200,
              provider: 'gw',
              model: 'claude-sonnet-4-6',
              session: 'sess-a',
              input: 100000,
              output: 10000,
              cacheRead: 50000,
              context: UsageContext(
                tools: 430,
                skills: 90,
                user: 500,
                detail: UsageContextDetail(shape: shape, results: {'Edit': 100}),
              ),
            ).encode(),
          );
          // Interleave failed zero-token burst errors + another session's calls.
          dayLines.add(
            UsageCall(
              at: t.add(const Duration(milliseconds: 10)),
              duration: const Duration(milliseconds: 20),
              status: UsageCall.cancelledStatus,
              provider: 'gw',
              model: 'claude-sonnet-4-6',
              session: 'sess-a',
              error: 'cancelled',
            ).encode(),
          );
          dayLines.add(
            UsageCall(
              at: baseTime
                  .add(const Duration(hours: 2))
                  .add(Duration(seconds: 20 + n * 30 + 2)),
              duration: const Duration(milliseconds: 400),
              status: 200,
              provider: 'gw',
              model: 'claude-sonnet-4-6',
              session: 'sess-b',
              input: 50000,
              output: 5000,
              costUsd: 0.42,
            ).encode(),
          );
        }
        File(p.join(usageDir, '2026-11-20.jsonl'))
            .writeAsStringSync('${dayLines.join('\n')}\n');
        File(p.join(usageDir, 'index.json')).writeAsStringSync(
          jsonEncode({
            'v': 1,
            's': {
              'sess-a': ['2026-11-20'],
              'sess-b': ['2026-11-20'],
            },
          }),
        );

        final usageFiles = UsageFiles(usageDir);
        UsageLedger.current = UsageLedger(
          usageFiles,
          clock: () => DateTime(2026, 11, 21, 9),
        );
        UsagePrices.current = UsagePrices({
          'gw/claude-sonnet-4-6': const ModelPrice(
            input: 3,
            output: 15,
            cacheRead: 0.3,
          ),
        });

        var fullHistoryReadCalls = 0;
        final cliAnswers = {
          'get_context_usage': {
            'maxTokens': 200000,
            'totalTokens': 15000,
            'categories': [
              {'name': 'Messages', 'tokens': 8000, 'kind': 'used'},
            ],
            'messageBreakdown': {
              'toolCallsByType': [
                {'name': 'Screenshot', 'callTokens': 10, 'resultTokens': 999999},
              ],
            },
          },
        };

        ChatSession openSession(String id, String filePath) {
          late final KernelDescriptor desc;
          desc = KernelDescriptor(
            id: 'claude-code',
            label: 'Claude Code',
            icon: Icons.auto_awesome_rounded,
            description: '',
            create: (ctx) => ClaudeCodeKernel(
              desc,
              ctx,
              start: (_) async => FakeCli(answers: cliAnswers),
              readHistoryPage: (rec, {required turns, before}) =>
                  ClaudeStorage.readPage(rec, turns: turns, before: before),
              readHistoryUntil: (rec, {required turns, before, required until}) =>
                  ClaudeStorage.readPage(
                    rec,
                    turns: turns,
                    before: before,
                    until: until,
                  ),
              searchEarlierHistory: (
                rec,
                pattern, {
                required caseSensitive,
                before,
              }) => ClaudeStorage.searchEarlier(
                rec,
                pattern,
                caseSensitive: caseSensitive,
                before: before,
              ),
              readHistory: (_) async {
                fullHistoryReadCalls++;
                return const [];
              },
            ),
          );
          return ChatSession(
            kernel: desc,
            kernels: [desc, ...MockKernels.all.skip(1)],
            kernelContext: KernelContext(
              cwd: projDir,
              resume: SessionRecord(
                id: id,
                title: id,
                updatedAt: baseTime,
                cwd: projDir,
                path: filePath,
              ),
            ),
            historyCount: 0,
          );
        }

        final sessionA = openSession('sess-a', pathA);
        final sessionB = openSession('sess-b', pathB);
        addTearDown(() {
          sessionA.dispose();
          sessionB.dispose();
        });

        var notifyCountA = 0;
        sessionA.addListener(() => notifyCountA++);

        // Wait for real isolate history replay + CLI context usage on sessionA.
        sessionA.attach();
        for (var i = 0;
            i < 60 && (sessionA.loadingHistory || sessionA.context?.detail == null);
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }

        // 1. Legacy `.idx.gz` upgraded to `.idx` + `.txt.gz` and cleaned up.
        expect(File(idxPathA).existsSync(), isTrue);
        expect(File(store.textsFilePath(pathA)!).existsSync(), isTrue);
        expect(legacyGzA.existsSync(), isFalse);

        // 2. `_readResults` full-file fallback was NEVER called!
        expect(fullHistoryReadCalls, 0);

        // 3. ToolResultTally matches post-compaction active branch (Screenshot=1500, Edit=100; pre-compact & dead branch excluded).
        final detail = sessionA.context!.detail!;
        expect(
          {for (final item in detail.toolUses) item.name: item.results},
          {'Screenshot': 1500, 'Edit': 100},
        );

        // 4. Batched replay notifications stayed tiny (not O(N) per entry).
        expect(notifyCountA, lessThan(10));
        expect(sessionA.hasEarlierHistory, isTrue);

        // 5. Mount real ChatHistoryView on sessionA and let UsageLedger.ofSessionCosts settle.
        await tester.pumpWidget(_localizedApp(ChatHistoryView(feed: sessionA)));
        for (var i = 0;
            i < 60 && !File(usageFiles.sessionCostPath('sess-a')).existsSync();
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Detailed reply for turn 16', findRichText: true),
          findsOneWidget,
        );
        // Binary `.cost` shard was lazily materialized for sess-a ONLY.
        expect(File(usageFiles.sessionCostPath('sess-a')).existsSync(), isTrue);
        expect(File(usageFiles.sessionMetaPath('sess-b')).existsSync(), isFalse);

        // 6. Search unloaded earlier turns via `.txt.gz` + jump directly via `loadUntil`.
        final hits = await tester.runAsync(
          () => sessionA.searchEarlier(RegExp('NEBULA_ANCHOR_ALPHA')),
        );
        expect(hits, hasLength(1));
        expect(hits!.single.promptUuid, 'u2');
        expect(hits.single.occurrences, 2);

        // Dead branch text must NEVER match searchEarlier.
        final deadHits = await tester.runAsync(
          () => sessionA.searchEarlier(RegExp('DEAD_BRANCH_SECRET_PROMPT')),
        );
        expect(deadHits, isEmpty);

        await tester.runAsync(() => sessionA.loadUntil('u2'));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        final promptsLoaded = [
          for (var i = 0; i < sessionA.itemCount; i++)
            if (sessionA.itemAt(i) case UserMessageItem(:final text)) text,
        ];
        expect(promptsLoaded.any((t) => t.contains('NEBULA_ANCHOR_ALPHA')), isTrue);

        // 7. Mount real ConversationUsageView side panel -> loads full shard with UsageShape.
        await tester.pumpWidget(
          _localizedApp(
            Row(
              children: [
                Expanded(child: ChatHistoryView(feed: sessionA)),
                SizedBox(
                  width: 420,
                  child: ConversationUsageView(
                    session: sessionA,
                    ledger: UsageLedger.current,
                  ),
                ),
              ],
            ),
          ),
        );
        for (var i = 0;
            i < 60 && find.byType(UsageOverview).evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(UsageOverview), findsOneWidget);
        // Scroll the side panel's ListView down to verify UsageCallsList builds cleanly.
        final usageList = find.descendant(
          of: find.byType(ConversationUsageView),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.byType(UsageCallsList),
          300,
          scrollable: usageList.first,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(UsageCallsList), findsOneWidget);

        // Switching ConversationUsageView from sessionA to sessionB clears old
        // summary and resets scroll so UsageOverview is visible at top for B.
        sessionB.attach();
        for (var i = 0; i < 60 && sessionB.loadingHistory; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpWidget(
          _localizedApp(
            Row(
              children: [
                Expanded(child: ChatHistoryView(feed: sessionB)),
                SizedBox(
                  width: 420,
                  child: ConversationUsageView(
                    session: sessionB,
                    ledger: UsageLedger.current,
                  ),
                ),
              ],
            ),
          ),
        );
        for (var i = 0;
            i < 60 &&
                (!File(usageFiles.sessionCostPath('sess-b')).existsSync() ||
                    find.byType(UsageOverview).evaluate().isEmpty);
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(UsageOverview), findsOneWidget);
        expect(
          find.textContaining('Detailed reply for turn 12', findRichText: true),
          findsOneWidget,
        );
        expect(File(usageFiles.sessionCostPath('sess-b')).existsSync(), isTrue);

        // 8. Switch back to A (exercises minimap sample cache + session switching).
        await tester.pumpWidget(_localizedApp(ChatHistoryView(feed: sessionA)));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      },
    );

    test(
      'E2E 2: cross-restart persistence, unbackfilled legacy writes, '
      'multi-session interleaving, cross-conversation search, clear/prune, '
      'and corruption self-healing',
      () async {
        final configDir = p.join(temp.path, 'claude-config-2');
        final usageDir = p.join(temp.path, 'usage-2');
        final projDir = p.join(temp.path, 'project-2');
        Directory(projDir).createSync(recursive: true);
        Directory(usageDir).createSync(recursive: true);

        final paths = AgentPaths.from({'CLAUDE_CONFIG_DIR': configDir});
        final s1Path = paths.sessionFile(projDir, 's1');
        final s2Path = paths.sessionFile(projDir, 's2');
        final baseTime = DateTime(2026, 11, 20, 9, 0, 0);

        File(s1Path)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            '${_buildRichSessionEntries(cwd: projDir, earlyKeyword: 'ORION_ONE', baseTime: baseTime, totalTurns: 5).map(jsonEncode).join('\n')}\n',
          );
        File(s2Path)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            '${_buildRichSessionEntries(cwd: projDir, earlyKeyword: 'LYRA_TWO', baseTime: baseTime, totalTurns: 4).map(jsonEncode).join('\n')}\n',
          );

        // Seed legacy Usage day files for s1, s2, and unbackfilled legacy s3.
        final d1 = DateTime(2026, 11, 18, 10);
        final d2 = DateTime(2026, 11, 20, 10);
        final shape = UsageShape(tools: {'Grep': 140});
        File(p.join(usageDir, '2026-11-18.jsonl')).writeAsStringSync(
          '${[
            UsageCall(at: d1, duration: Duration.zero, status: 200, provider: 'gw', model: 'm1', session: 's3', input: 1111).encode(),
            UsageCall(at: d1.add(const Duration(seconds: 5)), duration: Duration.zero, status: 200, provider: 'gw', model: 'm1', session: 's1', input: 2222).encode(),
          ].join('\n')}\n',
        );
        File(p.join(usageDir, '2026-11-20.jsonl')).writeAsStringSync(
          '${[
            shape.encode(),
            UsageCall(
              at: d2,
              duration: Duration.zero,
              status: 200,
              provider: 'gw',
              model: 'm1',
              session: 's1',
              input: 3333,
              context: UsageContext(tools: 140, detail: UsageContextDetail(shape: shape)),
            ).encode(),
            UsageCall(at: d2.add(const Duration(seconds: 1)), duration: Duration.zero, status: 200, provider: 'gw', model: 'm2', session: 's2', input: 4444).encode(),
          ].join('\n')}\n',
        );
        File(p.join(usageDir, 'index.json')).writeAsStringSync(
          jsonEncode({
            'v': 1,
            's': {
              's1': ['2026-11-18', '2026-11-20'],
              's2': ['2026-11-20'],
              's3': ['2026-11-18'],
            },
          }),
        );

        // Run 1: materialize s1 and s2, record on unbackfilled s3 BEFORE reading s3,
        // and interleave new calls on s1 & s2.
        final files1 = UsageFiles(usageDir);
        final ledger1 = UsageLedger(files1, clock: () => d2);
        addTearDown(ledger1.dispose);
        expect((await ledger1.ofSessionCosts('s1')).map((c) => c.input), [2222, 3333]);
        expect((await ledger1.ofSession('s2')).map((c) => c.input), [4444]);

        // Unbackfilled legacy s3 gets a new call today before ever being read.
        ledger1
          ..record(UsageCall(at: d2.add(const Duration(seconds: 10)), duration: Duration.zero, status: 200, provider: 'gw', model: 'm1', session: 's3', input: 5555))
          ..flush();
        expect(File(files1.sessionMetaPath('s3')).existsSync(), isFalse);

        // Interleave new calls for s1 and s2 on the same day.
        ledger1
          ..record(UsageCall(at: d2.add(const Duration(seconds: 12)), duration: Duration.zero, status: 200, provider: 'gw', model: 'm1', session: 's1', input: 6666, context: UsageContext(tools: 140, detail: UsageContextDetail(shape: shape))))
          ..record(UsageCall(at: d2.add(const Duration(seconds: 13)), duration: Duration.zero, status: 200, provider: 'gw', model: 'm2', session: 's2', input: 7777))
          ..flush();

        // Run 2: completely fresh UsageLedger simulating cold process restart!
        final ledger2 = UsageLedger(UsageFiles(usageDir), clock: () => d2);
        addTearDown(ledger2.dispose);
        expect((await ledger2.ofSession('s3')).map((c) => c.input), [1111, 5555]);
        expect((await ledger2.ofSessionCosts('s3')).map((c) => c.input), [1111, 5555]);
        final s1Full = await ledger2.ofSession('s1');
        expect(s1Full.map((c) => c.input), [2222, 3333, 6666]);
        expect(s1Full.last.context?.detail?.shape?.tools, shape.tools);
        expect((await ledger2.ofSessionCosts('s2')).map((c) => c.input), [4444, 7777]);

        // Corrupt `.cost` and `.meta` on disk -> Run 3 self-heals from day files!
        File(files1.sessionCostPath('s1')).writeAsBytesSync([0xff, 0x00, 0xaa]);
        File(files1.sessionMetaPath('s2')).writeAsStringSync('{broken json');
        final ledger3 = UsageLedger(UsageFiles(usageDir), clock: () => d2);
        addTearDown(ledger3.dispose);
        expect((await ledger3.ofSessionCosts('s1')).map((c) => c.input), [2222, 3333, 6666]);
        expect((await ledger3.ofSessionCosts('s2')).map((c) => c.input), [4444, 7777]);

        // Clear s1 -> removes s1 shard only; prune retentionDays=1 -> drops 2026-11-18 and invalidates s3 shard!
        await ledger3.clear(const UsageClearSpec(session: 's1'));
        expect(File(files1.sessionMetaPath('s1')).existsSync(), isFalse);
        expect(await ledger3.ofSessionCosts('s1'), isEmpty);
        ledger3.retentionDays = 1;
        await ledger3.prune();
        final ledger4 = UsageLedger(UsageFiles(usageDir), clock: () => d2);
        addTearDown(ledger4.dispose);
        expect((await ledger4.ofSessionCosts('s3')).map((c) => c.input), [5555]);
        expect((await ledger4.ofSessionCosts('s2')).map((c) => c.input), [4444, 7777]);

        // Cross-conversation search E2E across restarts + live append.
        final search1 = ClaudeConversationSearch(
          configDir: configDir,
          indexDir: ClaudeStorage.indexCacheDir,
        );
        expect((await search1.search('ORION_ONE')).single.sessionId, 's1');
        expect((await search1.search('LYRA_TWO')).single.sessionId, 's2');
        expect(await search1.search('DEAD_BRANCH_SECRET_PROMPT'), isEmpty);

        // Append a new prompt to s1, read via paging (`includeTexts: false`),
        // then verify fresh search instance sees BOTH old and appended turns!
        File(s1Path).writeAsStringSync(
          '${jsonEncode({'type': 'user', 'uuid': 'u_extra', 'parentUuid': 'a5', 'cwd': projDir, 'timestamp': d2.toUtc().toIso8601String(), 'message': {'role': 'user', 'content': 'APPENDED_QUASAR_TOKEN'}})}\n',
          mode: FileMode.append,
        );
        await ClaudeStorage.readPage(
          SessionRecord(id: 's1', title: 's1', updatedAt: d2, cwd: projDir, path: s1Path),
          turns: 2,
        );
        final search2 = ClaudeConversationSearch(
          configDir: configDir,
          indexDir: ClaudeStorage.indexCacheDir,
        );
        expect((await search2.search('ORION_ONE')).single.sessionId, 's1');
        expect((await search2.search('APPENDED_QUASAR_TOKEN')).single.sessionId, 's1');
      },
    );

    test(
      'E2E 3: PluginClaudeTransport lazy open via binary .idx -> initialize -> '
      'rename -> live turn hydration -> rewind -> cold readPage consistency',
      () async {
        final configDir = p.join(temp.path, 'claude-config-3');
        final projDir = p.join(temp.path, 'project-3');
        Directory(projDir).createSync(recursive: true);

        const sid = 'sess-plugin-e2e';
        final paths = AgentPaths.from({'CLAUDE_CONFIG_DIR': configDir});
        final sessionFile = paths.sessionFile(projDir, sid);
        final baseTime = DateTime(2026, 11, 20, 12);
        final initialEntries = _buildRichSessionEntries(
          cwd: projDir,
          earlyKeyword: 'PLUGIN_EARLY',
          baseTime: baseTime,
          totalTurns: 4,
          syncPluginRemoteId: 'remote-agy-999',
        );
        File(sessionFile)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('${initialEntries.map(jsonEncode).join('\n')}\n');

        // Pre-build binary `.idx` (just as `_replay` -> `readPage` does before `_launch`).
        final rec = SessionRecord(
          id: sid,
          title: sid,
          updatedAt: baseTime,
          cwd: projDir,
          path: sessionFile,
        );
        final firstPage = await ClaudeStorage.readPage(rec, turns: 2);
        expect(firstPage.toolResultTokens, {'Screenshot': 1500, 'Edit': 100});

        String? resumedRemoteId;
        final transport = await PluginClaudeTransport.start(
          ClaudeLaunch(
            cwd: projDir,
            resume: sid,
            pluginId: 'antigravity',
            model: 'gemini-4-neon',
          ),
          pluginId: 'antigravity',
          label: 'Antigravity',
          environment: {'CLAUDE_CONFIG_DIR': configDir},
          createKernel: (ctx) {
            resumedRemoteId = ctx.resume?.id;
            return _FakePluginKernel(
              ctx,
              onSend: (k, turn) {
                k.emit(
                  ItemUpserted(
                    k.nextSeq,
                    'reply-live',
                    const AssistantTextItem('Live plugin reply after lazy open'),
                  ),
                );
                k.emit(TurnEnded(k.nextSeq, turn.id));
              },
            );
          },
        );
        addTearDown(() async {
          transport.close();
          await transport.exited;
        });

        final controlResponses = <Map<String, Object?>>[];
        final sub = transport.messages.listen((m) {
          if (m['type'] == 'control_response') controlResponses.add(m);
        });
        addTearDown(sub.cancel);

        // Initialize resolves remoteSessionId from binary `.idx` without parsing JSONL.
        transport.write({
          'type': 'control_request',
          'request_id': 'r-init',
          'request': {'subtype': 'initialize'},
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(resumedRemoteId, 'remote-agy-999');

        // Rename before hydration persists custom-title cleanly.
        transport.write({
          'type': 'control_request',
          'request_id': 'r-ren',
          'request': {'subtype': 'rename_session', 'title': 'Renamed E2E'},
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // First live turn triggers lazy hydration & links parentUuid -> 'a4'.
        final turnDone = transport.messages.firstWhere((m) => m['type'] == 'result');
        transport.write({
          'type': 'user',
          'uuid': 'u5',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Live follow up'},
            ],
          },
        });
        await turnDone;

        // Cold `ClaudeStorage.readPage` immediately sees u5 and the live reply incrementally!
        final afterTurnPage = await ClaudeStorage.readPage(rec, turns: 2);
        expect(
          afterTurnPage.entries.any((e) => e['uuid'] == 'u5'),
          isTrue,
        );
        expect(afterTurnPage.toolResultTokens, {'Screenshot': 1500, 'Edit': 100});

        // Rewind to u5 works on hydrated store.
        transport.write({
          'type': 'control_request',
          'request_id': 'r-rew',
          'request': {
            'subtype': 'rewind_conversation',
            'target_message_uuid': 'u5',
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final rewResp = controlResponses.firstWhere(
          (m) => (m['response'] as Map?)?['request_id'] == 'r-rew',
        );
        expect(
          ((rewResp['response']! as Map)['response']! as Map)['rewound'],
          isTrue,
        );

        // Persisted custom-title survived hydration.
        final resumed = SessionStore.resume(
          sessionId: sid,
          cwd: projDir,
          file: sessionFile,
          persist: false,
        );
        expect(resumed.title, 'Renamed E2E');
      },
    );

    test(
      'E2E 4: RemoteServer <-> RemoteClient JSON-RPC transmits toolResultTokens '
      'on page 1 only and matches full ToolResultTally',
      () async {
        final remote = await RemoteHarness.start();
        addTearDown(remote.close);

        final proj = Directory.systemTemp.createTempSync('baocode_rpc_e2e_');
        addTearDown(() => proj.deleteSync(recursive: true));
        final root = proj.resolveSymbolicLinksSync();
        final entries = _buildRichSessionEntries(
          cwd: root,
          earlyKeyword: 'RPC_EARLY',
          baseTime: DateTime(2026, 11, 20, 15),
          totalTurns: 8,
        );
        final sessionPath = p.join(proj.path, 'rpc-sess.jsonl');
        File(sessionPath)
            .writeAsStringSync('${entries.map(jsonEncode).join('\n')}\n');

        // Ground truth from full history over RPC.
        final whole = await remote.client.claudeHistory(sessionPath);
        final expectedTally = ToolResultTally();
        for (final entry in whole) {
          expectedTally.add(entry);
        }

        // Page 1 over real JSON-RPC includes exact `toolResultTokens`.
        final page1 = await remote.client.claudeHistoryPage(
          sessionPath,
          turns: 2,
        );
        expect(page1.earlier, 'u7');
        expect(page1.toolResultTokens, equals(expectedTally.byTool));
        expect(page1.toolResultTokens, {'Screenshot': 1500, 'Edit': 100});

        // Page 2 (`before != null`) omits `toolResultTokens`.
        final page2 = await remote.client.claudeHistoryPage(
          sessionPath,
          turns: 2,
          before: page1.earlier,
        );
        expect(page2.earlier, 'u5');
        expect(page2.toolResultTokens, isNull);
      },
    );
  });
}
