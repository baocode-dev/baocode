import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/local.dart' show ClaudeSessions;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_mock_data.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../kernel/fake_antigravity_plugin_manager.dart';

void main() {
  group('SwarmModel & parsers', () {
    test('parses mentions, numbered shard groups, @all, and @#channel', () {
      final roster = {'coordinator', 'fix-1', 'fix-2', 'verifier'};
      final r = parseMentions(
        '@fix please verify with @VERIFIER and @#parser, also @all check #4',
        roster,
      );
      expect(r.mentions, containsAll(['fix-1', 'fix-2', 'verifier']));
      expect(r.channels, ['parser']);
      expect(r.isAll, isTrue);
    });

    test('builds SwarmSnapshot from real Antigravity swarm disk layout', () {
      final membersJson = jsonEncode({
        'title': 'Parallel parser refactor',
        'members': {
          'coordinator': {
            'conversation_id': 'conv-coord',
            'role': 'coordinator',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 4,
            'killed': false,
            'model': 'gemini-4-neon-high',
          },
          'parser': {
            'conversation_id': 'conv-parser',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'working',
            'workspace_mode': 'share',
            'last_read_seq': 3,
            'killed': false,
            'model': 'gemini-4-neon-high',
          },
          'verifier': {
            'conversation_id': 'conv-verifier',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 2,
            'killed': false,
            'model': 'claude-opus-5-5-high',
          },
          'old-worker': {
            'conversation_id': 'conv-old',
            'role': 'worker',
            'phase': 'KILLED',
            'killed': true,
            'model': 'gemini-3.8-flash-low',
          },
        },
      });
      final boardJsonl = [
        jsonEncode({
          'seq': 1,
          'agent': 'coordinator',
          'text': '@parser Refactor lib/parser.dart and post [done].',
          'time': '2026-11-28 18:30:00',
          'kind': 'brief',
        }),
        jsonEncode({
          'seq': 2,
          'agent': 'coordinator',
          'text': '@verifier Wait for @parser and verify tests.',
          'time': '2026-11-28 18:30:01',
          'kind': 'brief',
        }),
        jsonEncode({
          'seq': 3,
          'agent': 'parser',
          'text': '@verifier [done] Refactored parser, see #1. All unit tests pass.',
          'time': '2026-11-28 18:32:10',
        }),
        jsonEncode({
          'seq': 4,
          'agent': 'verifier',
          'text': '@coordinator [done] Verified #3, zero regressions.',
          'time': '2026-11-28 18:33:05',
        }),
      ].join('\n');
      final planJson = jsonEncode({
        'goal': {
          'title': 'Refactor parser safely',
          'line': 'Split lexing, update AST, verify tests.',
        },
        'tasks': {'parser': 'Refactor parser.dart', 'verifier': 'Verify diff'},
        'threads': [
          {
            'id': 't-parse',
            'title': 'Parser core',
            'goal': 'Clean AST output',
            'tasks': ['parser', 'verifier'],
          },
        ],
      });

      final parserTranscript = [
        jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'model': 'gemini-4-neon-high',
          'input_tokens': 12400,
          'output_tokens': 320,
          'tool_calls': [
            {
              'name': 'edit_file',
              'args': {'Path': '"/repo/lib/parser.dart"'},
            },
          ],
        }),
      ].join('\n');

      final snap = buildSwarmSnapshot(
        swarmId: 'conv-coord',
        membersJson: membersJson,
        boardJsonl: boardJsonl,
        planJson: planJson,
        transcripts: {
          'conv-parser': summarizeWorkerTranscript(parserTranscript),
        },
      );

      expect(snap, isNotNull);
      expect(snap!.title, 'Parallel parser refactor');
      expect(snap.headSeq, 4);
      expect(snap.members.length, 4);
      expect(snap.activeCount, 1); // parser is actively working
      expect(snap.killedCount, 1);
      expect(
        snap.memberNamed('parser')!.currentActivity,
        'Editing parser.dart',
      );
      expect(snap.memberNamed('parser')!.workspaceMode, 'share');
      expect(snap.memberNamed('verifier')!.unreadCount, 2);
      expect(snap.plan?.goalTitle, 'Refactor parser safely');
      expect(snap.edges.length, 4);
      expect(snap.edgesUpTo(2).length, 2);

      // JSON round-trip preserves all fields.
      final roundTrip = SwarmSnapshot.fromJson(snap.toJson());
      expect(roundTrip.title, snap.title);
      expect(roundTrip.messages.length, snap.messages.length);
      expect(roundTrip.members.length, snap.members.length);
      expect(roundTrip.edges.length, snap.edges.length);
      expect(roundTrip.plan?.threads.first.title, 'Parser core');
    });

    test('summarizeWorkerTranscript compacts long transcripts while keeping exact token totals and recent 120 steps', () {
      final lines = <String>[];
      for (var i = 1; i <= 260; i++) {
        lines.add(
          jsonEncode({
            'step_index': i,
            'type': 'PLANNER_RESPONSE',
            'status': 'DONE',
            'input_tokens': 10,
            'output_tokens': 5,
            'tool_calls': [
              {
                'name': 'read_file',
                'args': {'Path': '"/repo/file_$i.dart"'},
              },
            ],
          }),
        );
        lines.add(
          jsonEncode({
            'step_index': i * 1000,
            'type': 'GENERIC',
            'status': 'DONE',
            'content': 'output $i',
          }),
        );
      }
      final summary = summarizeWorkerTranscript(lines.join('\n'));
      expect(summary.hasTranscript, isTrue);
      expect(summary.isWorking, isTrue);
      expect(summary.stepsCount, 260);
      expect(summary.totalTokens, 260 * 15);
      expect(summary.steps, hasLength(120));
      expect(summary.steps.first.index, 141);
      expect(summary.steps.last.index, 260);
      expect(summary.steps.last.detail, 'output 260');
    });

    test('ClaudeTranslator projects swarm workers into native AgentItem, KernelTask, and AgentMessageCard bubbles', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );

      // Coordinator calls swarm(action: 'add') for two workers.
      translator.translate({
        'type': 'assistant',
        'message': {
          'id': 'm1',
          'content': [
            {
              'type': 'tool_use',
              'id': 'call-add-1',
              'name': 'Swarm',
              'input': {
                'action': 'add',
                'name': 'model-auditor',
                'brief': 'Audit lib/swarm/swarm_model.dart',
                'model': 'gemini-4-neon-high',
              },
            },
            {
              'type': 'tool_use',
              'id': 'call-add-2',
              'name': 'Swarm',
              'input': {
                'action': 'add',
                'name': 'ui-auditor',
                'brief': 'Audit UI components',
              },
            },
          ],
        },
      });

      // Each added worker immediately appears as a native AgentItem card.
      final initialAgents = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final AgentItem a) a,
      ];
      expect(initialAgents, hasLength(2));
      expect(initialAgents[0].id, 'swarm-worker:model-auditor');
      expect(initialAgents[0].description, '@model-auditor');
      expect(initialAgents[0].prompt, 'Audit lib/swarm/swarm_model.dart');
      expect(initialAgents[0].status, CommandStatus.running);
      expect(initialAgents[1].id, 'swarm-worker:ui-auditor');

      // SwarmWatcher delivers a live snapshot with steps + a board post.
      final snapshot = SwarmSnapshot(
        swarmId: 'swarm-1',
        title: 'Parallel Audit',
        members: [
          const SwarmMember(
            name: 'coordinator',
            conversationId: 'conv-coord',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
          ),
          const SwarmMember(
            name: 'model-auditor',
            conversationId: 'conv-model',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.working,
            model: 'gemini-4-neon-high',
            stepsCount: 3,
            totalTokens: 4200,
            currentActivity: 'Reading swarm_model.dart',
            steps: [
              SwarmWorkerStep(
                index: 1,
                kind: 'tool',
                title: 'Reading swarm_model.dart',
                detail: 'Read 1200 lines',
              ),
            ],
          ),
          const SwarmMember(
            name: 'ui-auditor',
            conversationId: 'conv-ui',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            model: 'claude-opus-5-5',
            stepsCount: 5,
            totalTokens: 6100,
            steps: [
              SwarmWorkerStep(
                index: 1,
                kind: 'tool',
                title: 'Checking hover colors',
              ),
              SwarmWorkerStep(
                index: 2,
                kind: 'reply',
                title: 'UI audit complete',
                detail: 'All hover tokens verified.',
              ),
            ],
          ),
        ],
        messages: [
          const SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            text: '@model-auditor Audit swarm_model.dart',
            kind: 'brief',
            mentions: ['model-auditor'],
          ),
          const SwarmMessage(
            seq: 2,
            agent: 'ui-auditor',
            text: '@coordinator [done] Verified hover tokens and subagent layout.',
            mentions: ['coordinator'],
          ),
        ],
      );

      translator.applySwarm(snapshot);

      // Workers updated in place (no duplicate cards) with children & result.
      final agents = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final AgentItem a) a,
      ];
      expect(agents, hasLength(2));
      final modelAgent = agents.firstWhere(
        (a) => a.description == '@model-auditor',
      );
      final uiAgent = agents.firstWhere((a) => a.description == '@ui-auditor');
      expect(modelAgent.status, CommandStatus.running);
      expect(modelAgent.activity, 'Reading swarm_model.dart');
      expect(modelAgent.toolUses, 3);
      expect(modelAgent.tokens, 4200);
      expect(modelAgent.children, hasLength(1));
      expect(uiAgent.status, CommandStatus.succeeded);
      expect(uiAgent.children, hasLength(2));
      expect(uiAgent.result, contains('[done] Verified hover tokens'));

      // Running worker appears as native KernelTask for ActivityStrip; finished
      // worker is not running.
      final runningTasks = transcript.tasks
          .where((t) => t.status == CommandStatus.running)
          .toList();
      expect(runningTasks, hasLength(1));
      expect(runningTasks.single.id, 'swarm-worker:model-auditor');
      expect(runningTasks.single.kind, KernelTaskKind.agent);
      expect(runningTasks.single.toolUseId, 'swarm-worker:model-auditor');

      // Non-brief worker board post appears as native AgentMessageCard bubble.
      final bubbles = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final UserMessageItem m
              when m.fromAgent != null)
            m,
      ];
      expect(bubbles, hasLength(1));
      expect(bubbles.single.fromAgent, '@ui-auditor');
      expect(bubbles.single.text, contains('[done] Verified hover tokens'));
    });

    test('parses thinking + batched tool_calls 1-to-1 and maps to native ChatItems', () {
      final jsonl = [
        jsonEncode({
          'step_index': 2,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'model': 'gemini-4-neon-high',
          'input_tokens': 1000,
          'output_tokens': 200,
          'thinking': '先读取 swarm_model.dart，再运行相关测试。',
          'tool_calls': [
            {
              'name': 'read_file',
              'args': {
                'Path': '"/Users/me/lib/swarm/swarm_model.dart"',
                'StartLine': '1',
                'EndLine': '800',
              },
            },
            {
              'name': 'run_command',
              'args': {
                'CommandLine':
                    '"flutter test test/swarm/swarm_model_test.dart"',
                'toolSummary': '"Run swarm tests"',
              },
            },
          ],
        }),
        jsonEncode({
          'step_index': 3,
          'type': 'GENERIC',
          'status': 'DONE',
          'content': 'Created At: 2026-11-28\nShowing lines 1-800',
        }),
        jsonEncode({
          'step_index': 4,
          'type': 'GENERIC',
          'status': 'DONE',
          'content': 'Created At: 2026-11-28\nAll tests passed!',
        }),
      ].join('\n');

      final steps = parseWorkerTranscriptSteps(jsonl);
      expect(steps, hasLength(3));
      expect(steps[0].kind, 'thought');
      expect(steps[0].detail, contains('先读取 swarm_model.dart'));
      expect(steps[1].kind, 'tool');
      expect(steps[1].toolName, 'read_file');
      expect(steps[1].path, '/Users/me/lib/swarm/swarm_model.dart');
      expect(steps[1].target, 'swarm_model.dart');
      expect(steps[1].range, 'L1-800');
      expect(steps[1].detail, 'Showing lines 1-800');
      expect(steps[2].kind, 'tool');
      expect(steps[2].toolName, 'run_command');
      expect(steps[2].target, 'flutter test test/swarm/swarm_model_test.dart');
      expect(steps[2].detail, 'All tests passed!');

      // Stale transcripts (written before current agy process started) are not
      // reported as zombie working.
      final staleSummary = summarizeWorkerTranscript(jsonl, stale: true);
      expect(staleSummary.isWorking, isFalse);
      expect(staleSummary.stale, isTrue);

      // Translator converts steps into native ThinkingItem / ToolCallItem / TerminalItem.
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      );
      translator.applySwarm(
        SwarmSnapshot(
          swarmId: 's2',
          title: 'Audit',
          members: [
            SwarmMember(
              name: 'model-auditor',
              conversationId: 'c1',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.waiting,
              stepsCount: 1,
              steps: steps,
            ),
          ],
          messages: const [
            SwarmMessage(
              seq: 1,
              agent: 'verifier',
              text: '@all Check edge cases',
              isAll: true,
            ),
          ],
        ),
      );
      final agent = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final AgentItem a) a,
      ].single;
      expect(agent.children.whereType<UserMessageItem>(), hasLength(1));
      expect(agent.children.whereType<ThinkingItem>(), hasLength(1));
      final read = agent.children.whereType<ToolCallItem>().single;
      expect(read.kind, ToolKind.read);
      expect(read.path, '/Users/me/lib/swarm/swarm_model.dart');
      expect(read.detail, 'L1-800');
      final term = agent.children.whereType<TerminalItem>().single;
      expect(term.command, 'flutter test test/swarm/swarm_model_test.dart');
      expect(term.output, 'All tests passed!');

      // User stop override transitions working -> stopped immediately.
      final stoppedSnap = buildSwarmSnapshot(
        swarmId: 's2',
        membersJson: jsonEncode({
          'title': 'Audit',
          'members': {
            'model-auditor': {
              'conversation_id': 'c1',
              'role': 'worker',
              'wake_mode': 'working',
            },
          },
        }),
        boardJsonl: '',
        transcripts: {'c1': summarizeWorkerTranscript(jsonl)},
        stoppedMembers: const {'model-auditor'},
      )!;
      expect(stoppedSnap.members.single.status, SwarmMemberStatus.stopped);

      // @member suggestion serializes cleanly to `@model-auditor`.
      const suggestion = Suggestion.member(
        name: 'model-auditor',
        detail: 'Gemini 4 Neon',
        group: 'Audit',
      );
      final embed = ComposerTokenEmbed.fromSuggestion(suggestion);
      expect(embed.plainText, '@model-auditor');
    });

    test('paged swarm replay interleaves board posts chronologically without appending earlier workers/posts at the bottom, and live resume respects high-water mark', () {
      final snapshot = SwarmSnapshot(
        swarmId: 'swarm-paged',
        title: 'Remote screen fixes',
        members: [
          const SwarmMember(
            name: 'coordinator',
            conversationId: 'c-coord',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.working,
          ),
          SwarmMember(
            name: 'win-linux',
            conversationId: 'c-wl',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            model: 'gemini-4-neon',
            brief: 'Fix Windows & Linux capture',
            stepsCount: 4,
            totalTokens: 1200,
            steps: const [
              SwarmWorkerStep(
                index: 1,
                kind: 'tool',
                title: 'Edit dxgi_capture.cpp',
                toolName: 'edit_file',
              ),
            ],
          ),
          const SwarmMember(
            name: 'verifier',
            conversationId: 'c-ver',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            model: 'gemini-4-neon',
            brief: 'Verify fixes',
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            text: '@win-linux Fix Windows & Linux capture',
            kind: 'brief',
            timestamp: DateTime.utc(2026, 11, 29, 4, 45, 0),
            mentions: const ['win-linux'],
          ),
          SwarmMessage(
            seq: 2,
            agent: 'win-linux',
            text: '@coordinator [done] Phase 1 complete',
            timestamp: DateTime.utc(2026, 11, 29, 5, 10, 0),
            mentions: const ['coordinator'],
          ),
          SwarmMessage(
            seq: 3,
            agent: 'verifier',
            text: '@coordinator [done] Verified all 4 fixes PASS',
            timestamp: DateTime.utc(2026, 11, 29, 7, 53, 38),
            mentions: const ['coordinator'],
          ),
        ],
      );

      // Page 2 (latest page loaded first on open): starts at 07:53:00, ends
      // with a user follow-up and final assistant reply at 08:09:40.
      // Neither worker was added on this page.
      final latestPage = <Map<String, Object?>>[
        {
          'type': 'user',
          'uuid': 'u-check',
          'timestamp': '2026-11-29T07:53:00.000Z',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '修完合进 main'},
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-read',
          'timestamp': '2026-11-29T07:53:44.000Z',
          'message': {
            'id': 'msg_agy_1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_board_1',
                'name': 'SwarmBoard',
                'input': {'since': '2'},
              },
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-merged',
          'timestamp': '2026-11-29T07:55:17.000Z',
          'message': {
            'id': 'msg_agy_2',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'PR #1382 merged.'},
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'u-test',
          'timestamp': '2026-11-29T07:55:43.000Z',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '发测试包我看下'},
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-final',
          'timestamp': '2026-11-29T08:09:40.000Z',
          'message': {
            'id': 'msg_agy_3',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': '测试包已经全部出好了'},
            ],
          },
        },
      ];

      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      final emittedSeqs = <int>{};
      final seenWorkers = <String>{};

      final latestStart = translator.replayEntriesWithSwarm(
        latestPage,
        swarm: snapshot,
        hasEarlier: true,
        emittedSwarmSeqs: emittedSeqs,
        seenSwarmWorkers: seenWorkers,
      );
      translator.endReplay();
      translator.replaying = false;

      final items = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ];

      // Final item MUST be the final assistant reply, never trailing swarm cards/messages!
      expect(items.last, isA<AssistantTextItem>());
      expect((items.last as AssistantTextItem).text, '测试包已经全部出好了');

      // Earlier page's workers were NOT appended to the latest page.
      expect(items.whereType<AgentItem>(), isEmpty);

      // Only seq 3 (07:53:38) falls inside the latest page, placed BEFORE
      // the 07:53:44 SwarmBoard call and well before the final reply.
      final swarmBubbles = items
          .whereType<UserMessageItem>()
          .where((m) => m.fromAgent != null)
          .toList();
      expect(swarmBubbles, hasLength(1));
      expect(swarmBubbles.single.fromAgent, '@verifier');
      final verifierIdx = items.indexOf(swarmBubbles.single);
      final finalIdx = items.length - 1;
      expect(verifierIdx, lessThan(finalIdx));
      expect(
        items.indexWhere((i) => i is UserMessageItem && i.text == '发测试包我看下'),
        greaterThan(verifierIdx),
      );

      // Now simulate loading Page 1 (earlier page) when the user scrolls up.
      final earlierPage = <Map<String, Object?>>[
        {
          'type': 'user',
          'uuid': 'u-init',
          'timestamp': '2026-11-29T04:44:00.000Z',
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '/swarm fix screen'},
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-add',
          'timestamp': '2026-11-29T04:45:00.000Z',
          'message': {
            'id': 'msg_agy_0',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_add_wl',
                'name': 'Swarm',
                'input': {
                  'action': 'add',
                  'name': 'win-linux',
                  'brief': 'Fix Windows & Linux capture',
                },
              },
              {
                'type': 'tool_use',
                'id': 'toolu_add_ver',
                'name': 'Swarm',
                'input': {
                  'action': 'add',
                  'name': 'verifier',
                  'brief': 'Verify fixes',
                },
              },
            ],
          },
        },
        {
          'type': 'assistant',
          'uuid': 'a-p1',
          'timestamp': '2026-11-29T05:15:00.000Z',
          'message': {
            'id': 'msg_agy_0b',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Phase 1 done.'},
            ],
          },
        },
      ];

      final earlierTranscript = Transcript();
      var earlierSeq = 0;
      final earlierTranslator = ClaudeTranslator(
        emit: earlierTranscript.apply,
        nextSeq: () => ++earlierSeq,
      )..replaying = true;
      earlierTranslator.replayEntriesWithSwarm(
        earlierPage,
        swarm: snapshot,
        pageEndUtc: latestStart,
        hasEarlier: false,
        emittedSwarmSeqs: emittedSeqs,
        seenSwarmWorkers: seenWorkers,
      );
      earlierTranslator.endPage();

      final earlierItems = [
        for (var i = 0; i < earlierTranscript.length; i++)
          earlierTranscript.itemAt(i),
      ];
      // Both worker cards exist in place on Page 1 with populated steps/result.
      final p1Agents = earlierItems.whereType<AgentItem>().toList();
      expect(p1Agents, hasLength(2));
      final wlCard = p1Agents.firstWhere((a) => a.description == '@win-linux');
      expect(wlCard.children, hasLength(1));
      expect(wlCard.result, contains('Phase 1 complete'));

      // seq 2 (05:10) appears BEFORE 'Phase 1 done.' (05:15), and seq 3 is NOT duplicated.
      final p1Bubbles = earlierItems
          .whereType<UserMessageItem>()
          .where((m) => m.fromAgent != null)
          .toList();
      expect(p1Bubbles, hasLength(1));
      expect(p1Bubbles.single.fromAgent, '@win-linux');
      expect(
        earlierItems.indexOf(p1Bubbles.single),
        lessThan(
          earlierItems.indexWhere(
            (i) => i is AssistantTextItem && i.text == 'Phase 1 done.',
          ),
        ),
      );

      // Live resume: SwarmWatcher emits the full snapshot + a new post #4.
      // Old idle workers and old posts <= seq 3 must NOT be appended at the bottom!
      final liveSnapshot = SwarmSnapshot(
        swarmId: snapshot.swarmId,
        title: snapshot.title,
        members: snapshot.members,
        messages: [
          ...snapshot.messages,
          SwarmMessage(
            seq: 4,
            agent: 'verifier',
            text: '@coordinator New post after resume',
            timestamp: DateTime.utc(2026, 11, 29, 8, 15, 0),
            mentions: const ['coordinator'],
          ),
        ],
      );
      translator.applySwarm(liveSnapshot);

      final liveItems = [
        for (var i = 0; i < transcript.length; i++) transcript.itemAt(i),
      ];
      // Idle historical workers still not appended to the tail.
      expect(liveItems.whereType<AgentItem>(), isEmpty);
      // Only the new post #4 was appended after the final reply; #2 was NOT.
      final liveBubbles = liveItems
          .whereType<UserMessageItem>()
          .where((m) => m.fromAgent != null)
          .toList();
      expect(liveBubbles.map((b) => b.text).toList(), [
        '@coordinator [done] Verified all 4 fixes PASS',
        '@coordinator New post after resume',
      ]);
    });
  });

  test('ClaudeCodeKernel restores swarm snapshot and subagent transcripts via '
      'KernelPluginManager (local and remote)', () async {
    final previous = KernelPluginManager.current;
    final restoredCalls = <Map<String, Object?>>[];
    final transcriptCalls = <Map<String, Object?>>[];
    final sampleSnapshot = buildSwarmSnapshot(
      swarmId: 'agy-swarm-1',
      membersJson: jsonEncode({
        'title': 'Restored Swarm',
        'members': {
          'coordinator': {
            'conversation_id': 'agy-swarm-1',
            'role': 'coordinator',
            'phase': 'RUNNING',
            'wake_mode': 'waiting',
            'killed': false,
          },
          'worker-a': {
            'conversation_id': '11111111-2222-3333-4444-555555555555',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'waiting',
            'killed': false,
          },
        },
      }),
      boardJsonl: jsonEncode({
        'seq': 1,
        'agent': 'coordinator',
        'kind': 'brief',
        'text': '@worker-a ship it',
      }),
    );
    KernelPluginManager.current = FakeAntigravityPluginManager(
      onRestoreSwarm: (id, {required sessionId, remoteSessionId, cwd}) async {
        restoredCalls.add({
          'id': id,
          'sessionId': sessionId,
          'remoteSessionId': remoteSessionId,
          'cwd': cwd,
        });
        return sampleSnapshot?.toJson();
      },
      onReadSwarmTranscript: (id, {required conversationId, cwd}) async {
        transcriptCalls.add({
          'id': id,
          'conversationId': conversationId,
          'cwd': cwd,
        });
        return [
          const SwarmWorkerStep(
            index: 1,
            kind: 'thought',
            title: 'Reading files',
          ).toJson(),
        ];
      },
    );
    addTearDown(() => KernelPluginManager.current = previous);

    final session = SessionRecord(
      id: 'claude-sess-1',
      title: 'Swarm',
      updatedAt: DateTime.utc(2026),
      cwd: 'ssh://dev/home/me/app',
      path: '/remote/claude-sess-1.jsonl',
    );
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(cwd: 'ssh://dev/home/me/app', resume: session),
      providers: ModelProviders.memory(),
      start: (_) async => MockClaudeCodeTransport(),
      readHistory: (_) async => [
        {'type': 'antigravity-session', 'agySessionId': 'agy-swarm-1'},
        {
          'type': 'assistant',
          'uuid': 'a1',
          'message': {
            'id': 'msg_agy_1',
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'tu-1',
                'name': 'Agent',
                'input': {'prompt': 'hi'},
              },
            ],
          },
        },
        {
          'type': 'user',
          'uuid': 'u1',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'tool_result',
                'tool_use_id': 'tu-1',
                'content':
                    'conversation_id: 11111111-2222-3333-4444-555555555555',
              },
            ],
          },
        },
      ],
    );
    addTearDown(kernel.dispose);
    final transcript = Transcript();
    kernel.events.listen(transcript.apply);
    await pumpEventQueue();

    expect(restoredCalls, [
      {
        'id': 'antigravity',
        'sessionId': 'claude-sess-1',
        'remoteSessionId': 'agy-swarm-1',
        'cwd': 'ssh://dev/home/me/app',
      },
    ]);
    expect(transcriptCalls, [
      {
        'id': 'antigravity',
        'conversationId': '11111111-2222-3333-4444-555555555555',
        'cwd': 'ssh://dev/home/me/app',
      },
    ]);
    expect(transcript.swarm?.title, 'Restored Swarm');
  });

  test('resumed session without restored swarm treats first live swarm_update '
      'as history and only emits subsequent posts', () async {
    final previous = KernelPluginManager.current;
    KernelPluginManager.current = FakeAntigravityPluginManager(
      onRestoreSwarm: (_, {required sessionId, remoteSessionId, cwd}) async =>
          null,
    );
    addTearDown(() => KernelPluginManager.current = previous);

    final membersJson = jsonEncode({
      'title': 'Resumed Swarm',
      'members': {
        'coordinator': {
          'conversation_id': 'agy-swarm-2',
          'role': 'coordinator',
          'phase': 'RUNNING',
          'wake_mode': 'waiting',
          'killed': false,
        },
        'worker-a': {
          'conversation_id': '22222222-2222-2222-2222-222222222222',
          'role': 'worker',
          'phase': 'RUNNING',
          'wake_mode': 'waiting',
          'killed': false,
        },
      },
    });
    final brief = jsonEncode({
      'seq': 1,
      'agent': 'coordinator',
      'kind': 'brief',
      'text': '@worker-a ship it',
    });
    final oldPost = jsonEncode({
      'seq': 2,
      'agent': 'worker-a',
      'text': '@coordinator Historical reply',
    });
    final newPost = jsonEncode({
      'seq': 3,
      'agent': 'worker-a',
      'text': '@coordinator New live reply',
    });
    final initial = buildSwarmSnapshot(
      swarmId: 'agy-swarm-2',
      membersJson: membersJson,
      boardJsonl: '$brief\n$oldPost',
    )!;
    final updated = buildSwarmSnapshot(
      swarmId: 'agy-swarm-2',
      membersJson: membersJson,
      boardJsonl: '$brief\n$oldPost\n$newPost',
    )!;

    final transport = _SwarmUpdateTransport();
    final session = SessionRecord(
      id: 'claude-sess-2',
      title: 'Swarm',
      updatedAt: DateTime.utc(2026),
      cwd: '/tmp/app',
      path: '/tmp/app/claude-sess-2.jsonl',
    );
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(cwd: '/tmp/app', resume: session),
      providers: ModelProviders.memory(),
      start: (_) async => transport,
      readHistory: (_) async => const [],
    );
    addTearDown(kernel.dispose);
    final transcript = Transcript();
    kernel.events.listen(transcript.apply);
    kernel.prepare();
    await pumpEventQueue();

    transport.push({
      'type': 'system',
      'subtype': 'swarm_update',
      'swarm': initial.toJson(),
    });
    await pumpEventQueue();

    List<UserMessageItem> agentBubbles() => [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case final UserMessageItem msg
            when msg.fromAgent != null)
          msg,
    ];
    expect(agentBubbles(), isEmpty);
    expect(transcript.swarm?.title, 'Resumed Swarm');

    transport.push({
      'type': 'system',
      'subtype': 'swarm_update',
      'swarm': updated.toJson(),
    });
    await pumpEventQueue();

    expect(agentBubbles().map((m) => m.text).toList(), [
      '@coordinator New live reply',
    ]);
  });

  test('ClaudeCodeKernel restores swarm through real ClaudeSessions.readPage '
      'even when antigravity-session marker sits on an earlier page', () async {
    final temp = Directory.systemTemp.createTempSync('swarm_paged_resume_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final indexDir = p.join(temp.path, 'idx');

    // Write 14 turns (> _firstTurns = 10) with the antigravity-session marker
    // on turn 1 so it falls outside the latest page window.
    final lines = <Map<String, Object?>>[
      {
        'type': 'user',
        'uuid': 'u1',
        'parentUuid': null,
        'timestamp': '2026-11-29T05:00:00.000Z',
        'message': {'role': 'user', 'content': '/swarm build feature'},
      },
      {
        'type': 'assistant',
        'uuid': 'a1',
        'parentUuid': 'u1',
        'timestamp': '2026-11-29T05:01:00.000Z',
        'message': {
          'id': 'msg_agy_1',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Started swarm.'},
          ],
        },
      },
      {'type': 'antigravity-session', 'agySessionId': 'agy-paged-1'},
    ];
    var parent = 'a1';
    for (var n = 2; n <= 14; n++) {
      final min = n.toString().padLeft(2, '0');
      lines.add({
        'type': 'user',
        'uuid': 'u$n',
        'parentUuid': parent,
        'timestamp': '2026-11-29T06:$min:00.000Z',
        'message': {'role': 'user', 'content': 'Follow-up $n'},
      });
      lines.add({
        'type': 'assistant',
        'uuid': 'a$n',
        'parentUuid': 'u$n',
        'timestamp': '2026-11-29T06:$min:30.000Z',
        'message': {
          'id': 'msg_agy_$n',
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Reply $n'},
          ],
        },
      });
      parent = 'a$n';
    }
    final sessionFile = File(p.join(temp.path, 'claude-paged-1.jsonl'))
      ..writeAsStringSync('${lines.map(jsonEncode).join('\n')}\n');

    final restoredSnapshot = SwarmSnapshot(
      swarmId: 'agy-paged-1',
      title: 'Paged Swarm',
      members: const [
        SwarmMember(
          name: 'coordinator',
          conversationId: 'agy-paged-1',
          role: SwarmMemberRole.coordinator,
          status: SwarmMemberStatus.waiting,
        ),
        SwarmMember(
          name: 'worker-a',
          conversationId: '33333333-3333-3333-3333-333333333333',
          role: SwarmMemberRole.worker,
          status: SwarmMemberStatus.waiting,
        ),
      ],
      messages: [
        SwarmMessage(
          seq: 1,
          agent: 'coordinator',
          kind: 'brief',
          text: '@worker-a build it',
          timestamp: DateTime.utc(2026, 11, 29, 5, 0, 30),
          mentions: const ['worker-a'],
        ),
        // Earlier-page post (05:05) must not appear on the latest page.
        SwarmMessage(
          seq: 2,
          agent: 'worker-a',
          text: '@coordinator Earlier-page reply',
          timestamp: DateTime.utc(2026, 11, 29, 5, 5, 0),
          mentions: const ['coordinator'],
        ),
        // Latest-page post (06:10:15, between u10 and a10) MUST interleave in place.
        SwarmMessage(
          seq: 3,
          agent: 'worker-a',
          text: '@coordinator Latest-page reply',
          timestamp: DateTime.utc(2026, 11, 29, 6, 10, 15),
          mentions: const ['coordinator'],
        ),
      ],
    );

    final restoreCalls = <String?>[];
    final previous = KernelPluginManager.current;
    KernelPluginManager.current = FakeAntigravityPluginManager(
      onRestoreSwarm: (_, {required sessionId, remoteSessionId, cwd}) async {
        restoreCalls.add(remoteSessionId);
        return restoredSnapshot.toJson();
      },
    );
    addTearDown(() => KernelPluginManager.current = previous);

    final transport = _SwarmUpdateTransport();
    final session = SessionRecord(
      id: 'claude-paged-1',
      title: 'Paged Swarm',
      updatedAt: DateTime.utc(2026, 11, 29, 6, 15),
      cwd: temp.path,
      path: sessionFile.path,
    );
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(cwd: temp.path, resume: session),
      providers: ModelProviders.memory(),
      start: (_) async => transport,
      readHistoryPage: (s, {required turns, before}) => ClaudeSessions.readPage(
        s.path!,
        turns: turns,
        before: before,
        indexDir: indexDir,
      ),
    );
    addTearDown(kernel.dispose);
    final transcript = Transcript();
    kernel.events.listen(transcript.apply);
    kernel.prepare();
    await pumpEventQueue();
    // Wait for Isolate.run inside ClaudeSessions.readPage to finish.
    for (var i = 0; i < 40 && restoreCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await pumpEventQueue();

    expect(restoreCalls, ['agy-paged-1']);
    expect(transcript.swarm?.title, 'Paged Swarm');

    List<UserMessageItem> agentBubbles() => [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case final UserMessageItem msg
            when msg.fromAgent != null)
          msg,
    ];
    // Only the latest-page post interleaved during replay; earlier-page #2 did not.
    expect(agentBubbles().map((m) => m.text).toList(), [
      '@coordinator Latest-page reply',
    ]);

    // Subsequent initial live swarm_update must not duplicate historical posts.
    transport.push({
      'type': 'system',
      'subtype': 'swarm_update',
      'swarm': restoredSnapshot.toJson(),
    });
    await pumpEventQueue();
    expect(agentBubbles().map((m) => m.text).toList(), [
      '@coordinator Latest-page reply',
    ]);
  });

  test('resumed plain session starting a brand-new swarm renders first live '
      'swarm_update posts and completed helper workers', () async {
    final previous = KernelPluginManager.current;
    KernelPluginManager.current = FakeAntigravityPluginManager(
      onRestoreSwarm: (_, {required sessionId, remoteSessionId, cwd}) async =>
          null,
    );
    addTearDown(() => KernelPluginManager.current = previous);

    final transport = _SwarmUpdateTransport();
    final session = SessionRecord(
      id: 'claude-plain-resume',
      title: 'Plain Chat',
      updatedAt: DateTime.utc(2026, 11, 29),
      cwd: '/tmp/app',
      path: '/tmp/app/claude-plain-resume.jsonl',
    );
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(cwd: '/tmp/app', resume: session),
      providers: ModelProviders.memory(),
      start: (_) async => transport,
      readHistory: (_) async => [
        {
          'type': 'user',
          'uuid': 'u1',
          'message': {'role': 'user', 'content': 'earlier question'},
        },
      ],
    );
    addTearDown(kernel.dispose);
    final transcript = Transcript();
    kernel.events.listen(transcript.apply);
    kernel.prepare();
    await pumpEventQueue();

    // User starts a new /swarm in this resumed plain conversation.
    kernel.send(const KernelTurn(id: 'turn-swarm', text: '/swarm audit repo'));
    await pumpEventQueue();

    final now = DateTime.now().toUtc();
    final freshSwarm = SwarmSnapshot(
      swarmId: 'agy-new-swarm',
      title: 'Fresh Swarm',
      members: const [
        SwarmMember(
          name: 'coordinator',
          conversationId: 'agy-new-swarm',
          role: SwarmMemberRole.coordinator,
          status: SwarmMemberStatus.working,
        ),
        SwarmMember(
          name: 'helper-fast',
          conversationId: '44444444-4444-4444-4444-444444444444',
          role: SwarmMemberRole.worker,
          status: SwarmMemberStatus.waiting,
          brief: 'Quick check',
        ),
      ],
      messages: [
        SwarmMessage(
          seq: 1,
          agent: 'coordinator',
          kind: 'brief',
          text: '@helper-fast Quick check',
          timestamp: now,
          mentions: const ['helper-fast'],
        ),
        SwarmMessage(
          seq: 2,
          agent: 'helper-fast',
          text: '@coordinator Quick check done!',
          timestamp: now.add(const Duration(seconds: 1)),
          mentions: const ['coordinator'],
        ),
      ],
    );

    transport.push({
      'type': 'system',
      'subtype': 'swarm_update',
      'swarm': freshSwarm.toJson(),
    });
    await pumpEventQueue();

    final bubbles = [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case final UserMessageItem msg
            when msg.fromAgent != null)
          msg.text,
    ];
    final cards = [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case final AgentItem card) card.description,
    ];
    expect(bubbles, ['@coordinator Quick check done!']);
    expect(cards, ['@helper-fast']);
  });

  test(
    'resumed session where restoreSwarm failed and user sent a turn before '
    'first swarm_update suppresses old posts but emits fresh posts',
    () async {
      final previous = KernelPluginManager.current;
      KernelPluginManager.current = FakeAntigravityPluginManager(
        onRestoreSwarm: (_, {required sessionId, remoteSessionId, cwd}) async =>
            null,
      );
      addTearDown(() => KernelPluginManager.current = previous);

      final transport = _SwarmUpdateTransport();
      final session = SessionRecord(
        id: 'claude-mixed-resume',
        title: 'Mixed Swarm',
        updatedAt: DateTime.utc(2026, 11, 29),
        cwd: '/tmp/app',
        path: '/tmp/app/claude-mixed-resume.jsonl',
      );
      final kernel = ClaudeCodeKernel(
        MockKernels.claudeCode,
        KernelContext(cwd: '/tmp/app', resume: session),
        providers: ModelProviders.memory(),
        start: (_) async => transport,
        readHistory: (_) async => const [],
      );
      addTearDown(kernel.dispose);
      final transcript = Transcript();
      kernel.events.listen(transcript.apply);

      // User sends a new message before the first live swarm_update arrives.
      kernel.send(const KernelTurn(id: 'turn-resume', text: 'continue'));
      await pumpEventQueue();

      final now = DateTime.now().toUtc();
      final yesterday = now.subtract(const Duration(hours: 12));
      final mixedSnapshot = SwarmSnapshot(
        swarmId: 'agy-mixed-1',
        title: 'Mixed Swarm',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'agy-mixed-1',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.working,
          ),
          SwarmMember(
            name: 'old-idle',
            conversationId: '55555555-5555-5555-5555-555555555555',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
          ),
          SwarmMember(
            name: 'active-worker',
            conversationId: '66666666-6666-6666-6666-666666666666',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@old-idle Yesterday task',
            timestamp: yesterday,
            mentions: const ['old-idle'],
          ),
          SwarmMessage(
            seq: 2,
            agent: 'old-idle',
            text: '@coordinator Yesterday report',
            timestamp: yesterday.add(const Duration(minutes: 5)),
            mentions: const ['coordinator'],
          ),
          SwarmMessage(
            seq: 3,
            agent: 'active-worker',
            text: '@coordinator Fresh report after resume',
            timestamp: now.add(const Duration(seconds: 1)),
            mentions: const ['coordinator'],
          ),
        ],
      );

      transport.push({
        'type': 'system',
        'subtype': 'swarm_update',
        'swarm': mixedSnapshot.toJson(),
      });
      await pumpEventQueue();

      final bubbles = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final UserMessageItem msg
              when msg.fromAgent != null)
            msg.text,
      ];
      final cards = [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case final AgentItem card) card.description,
      ];
      expect(bubbles, ['@coordinator Fresh report after resume']);
      expect(cards, ['@active-worker']);
    },
  );

  group('SwarmSnapshot.stall deadlock detection', () {
    test('detects mutual-wait deadlock when mentioned workers park without replying', () {
      final membersJson = jsonEncode({
        'title': 'Debate swarm',
        'members': {
          'coordinator': {
            'conversation_id': 'c-coord',
            'role': 'coordinator',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 4,
            'killed': false,
          },
          'bull-proponent': {
            'conversation_id': 'c-bull',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'anything',
            'last_read_seq': 12,
            'killed': false,
          },
          'quant-skeptic': {
            'conversation_id': 'c-quant',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 12,
            'killed': false,
          },
          'bankroll-architect': {
            'conversation_id': 'c-bank',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'anything',
            'last_read_seq': 12,
            'killed': false,
          },
          'red-referee': {
            'conversation_id': 'c-ref',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'anything',
            'last_read_seq': 12,
            'killed': false,
          },
        },
      });
      final boardJsonl = [
        jsonEncode({
          'seq': 1,
          'agent': 'coordinator',
          'kind': 'brief',
          'text': '@bull-proponent Argue pro.',
        }),
        jsonEncode({
          'seq': 4,
          'agent': 'coordinator',
          'kind': 'brief',
          'text': '@red-referee Judge final verdict.',
        }),
        jsonEncode({
          'seq': 5,
          'agent': 'red-referee',
          'text': 'Baseline friction report.',
        }),
        jsonEncode({
          'seq': 9,
          'agent': 'bull-proponent',
          'text': 'Round 2 rebuttal.',
        }),
        jsonEncode({
          'seq': 11,
          'agent': 'quant-skeptic',
          'text': 'Audit complete for @red-referee.',
        }),
        jsonEncode({
          'seq': 12,
          'agent': 'bankroll-architect',
          'text': '@bull-proponent @quant-skeptic aligned; please @red-referee issue verdict.',
        }),
      ].join('\n');

      final snap = buildSwarmSnapshot(
        swarmId: 's-deadlock',
        membersJson: membersJson,
        boardJsonl: boardJsonl,
      )!;

      // `wake_mode: "anything"` resolves to waiting, not working.
      expect(
        snap.memberNamed('red-referee')!.status,
        SwarmMemberStatus.waiting,
      );
      expect(snap.activeCount, 0);
      expect(snap.isStalled, isTrue);

      final stall = snap.stall!;
      expect(stall.kind, SwarmStallKind.unansweredMention);
      expect(stall.refSeq, 12);
      // Ordered by oldest lastPostSeq first so the silent referee leads.
      expect(stall.primaryMember, 'red-referee');
      expect(stall.members, ['red-referee', 'bull-proponent', 'quant-skeptic']);
      expect(stall.unreadCount, 4);
      expect(
        snap.allAttention.any((a) => a.id == 'sys-stall' && a.kind == 'stuck'),
        isTrue,
      );
    });

    test('does not false-positive once a worker posts @coordinator [done] and coordinator reads it', () {
      final membersJson = jsonEncode({
        'title': 'Debate swarm',
        'members': {
          'coordinator': {
            'conversation_id': 'c-coord',
            'role': 'coordinator',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 15,
            'killed': false,
          },
          'bull-proponent': {
            'conversation_id': 'c-bull',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 15,
            'killed': false,
          },
          'quant-skeptic': {
            'conversation_id': 'c-quant',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 13,
            'killed': false,
          },
          'red-referee': {
            'conversation_id': 'c-ref',
            'role': 'worker',
            'phase': 'RUNNING',
            'wake_mode': 'mentions',
            'last_read_seq': 15,
            'killed': false,
          },
        },
      });
      final boardJsonl = [
        jsonEncode({
          'seq': 11,
          'agent': 'quant-skeptic',
          'text': 'Audit complete for @red-referee.',
        }),
        jsonEncode({
          'seq': 12,
          'agent': 'bankroll-architect',
          'text': '@bull-proponent @quant-skeptic @red-referee done.',
        }),
        jsonEncode({
          'seq': 13,
          'agent': 'coordinator',
          'text': '@red-referee Please issue final verdict.',
        }),
        jsonEncode({
          'seq': 14,
          'agent': 'red-referee',
          'text': '@coordinator [done] Final verdict issued.',
        }),
        jsonEncode({
          'seq': 15,
          'agent': 'bull-proponent',
          'text': '@coordinator @red-referee [done] Accepted verdict.',
        }),
      ].join('\n');

      final snap = buildSwarmSnapshot(
        swarmId: 's-done',
        membersJson: membersJson,
        boardJsonl: boardJsonl,
      )!;
      expect(snap.stall, isNull);
      expect(snap.isStalled, isFalse);
    });

    test(
      'detects unread posts when a worker finishes without @coordinator',
      () {
        final snap = SwarmSnapshot(
          swarmId: 's-unread',
          title: 'Unread Swarm',
          members: const [
            SwarmMember(
              name: 'coordinator',
              conversationId: 'c0',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.waiting,
              lastReadSeq: 1,
            ),
            SwarmMember(
              name: 'parser',
              conversationId: 'c1',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.waiting,
              lastReadSeq: 2,
              lastPostSeq: 2,
            ),
          ],
          messages: const [
            SwarmMessage(
              seq: 1,
              agent: 'coordinator',
              kind: 'brief',
              text: '@parser Fix it.',
              mentions: ['parser'],
            ),
            SwarmMessage(
              seq: 2,
              agent: 'parser',
              text: '[done] Fixed and tested.',
            ),
          ],
        );

        final stall = snap.stall!;
        expect(stall.kind, SwarmStallKind.unreadByCoordinator);
        expect(stall.refSeq, 2);
        expect(stall.unreadCount, 1);
      },
    );

    test('detects monitor [stall] posts and worker failures with priority', () {
      const baseMembers = [
        SwarmMember(
          name: 'coordinator',
          conversationId: 'c0',
          role: SwarmMemberRole.coordinator,
          status: SwarmMemberStatus.waiting,
          lastReadSeq: 2,
        ),
        SwarmMember(
          name: 'worker-a',
          conversationId: 'c1',
          role: SwarmMemberRole.worker,
          status: SwarmMemberStatus.waiting,
          lastReadSeq: 2,
          lastPostSeq: 2,
        ),
      ];
      final monitorStall = SwarmSnapshot(
        swarmId: 's-mon',
        title: 'Monitored',
        members: baseMembers,
        messages: const [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Start.',
            mentions: ['worker-a'],
          ),
          SwarmMessage(
            seq: 2,
            agent: 'monitor',
            text: '@coordinator [stall] Everyone has been waiting since 14:12.',
            mentions: ['coordinator'],
          ),
        ],
      );
      expect(monitorStall.stall?.kind, SwarmStallKind.explicitStall);
      expect(monitorStall.stall?.refSeq, 2);

      final quotaStall = SwarmSnapshot(
        swarmId: 's-quota',
        title: 'Quota',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 2,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            failure: 'RESOURCE_EXHAUSTED',
            failureIsQuota: true,
          ),
        ],
        messages: const [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Start.',
            mentions: ['worker-a'],
          ),
        ],
      );
      expect(quotaStall.stall?.kind, SwarmStallKind.memberFailed);
      expect(quotaStall.stall?.isQuota, isTrue);
      expect(quotaStall.stall?.primaryMember, 'worker-a');
      // Already represented by sys-worker-a, no duplicate sys-stall entry.
      expect(
        quotaStall.allAttention.where((a) => a.id == 'sys-stall'),
        isEmpty,
      );
    });

    test('returns null while any member is working or swarm is completed', () {
      final working = SwarmSnapshot(
        swarmId: 's-work',
        title: 'Working',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.working,
            lastReadSeq: 1,
          ),
        ],
        messages: const [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Work.',
            mentions: ['worker-a'],
          ),
        ],
      );
      expect(working.stall, isNull);

      final completed = SwarmSnapshot(
        swarmId: 's-complete',
        title: 'Done',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 2,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 2,
          ),
        ],
        messages: const [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Work.',
            mentions: ['worker-a'],
          ),
          SwarmMessage(seq: 2, agent: 'coordinator', text: '[done] All done.'),
        ],
      );
      expect(completed.stall, isNull);
    });

    test('respects grace period for inferred stalls but not failures or explicit alerts', () {
      final t0 = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final waiting = SwarmSnapshot(
        swarmId: 's-grace',
        title: 'Grace',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
            lastPostSeq: 0,
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Start.',
            mentions: const ['worker-a'],
            timestamp: t0,
          ),
        ],
      );

      expect(waiting.stallAt(now: t0.add(const Duration(seconds: 5))), isNull);
      expect(waiting.stallAt(now: t0.add(const Duration(seconds: 29))), isNull);
      expect(
        waiting.stallAt(now: t0.add(const Duration(seconds: 30)))?.kind,
        SwarmStallKind.unansweredMention,
      );

      final unread = SwarmSnapshot(
        swarmId: 's-grace-unread',
        title: 'Grace unread',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 2,
            lastPostSeq: 2,
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Start.',
            mentions: const ['worker-a'],
            timestamp: t0,
          ),
          SwarmMessage(
            seq: 2,
            agent: 'worker-a',
            text: '[done] Finished.',
            timestamp: t0.add(const Duration(seconds: 2)),
          ),
        ],
      );
      expect(unread.stallAt(now: t0.add(const Duration(seconds: 10))), isNull);
      expect(
        unread.stallAt(now: t0.add(const Duration(seconds: 32)))?.kind,
        SwarmStallKind.unreadByCoordinator,
      );

      final failedFresh = SwarmSnapshot(
        swarmId: 's-fail-fresh',
        title: 'Fail',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            failure: 'Boom',
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'coordinator',
            kind: 'brief',
            text: '@worker-a Start.',
            mentions: const ['worker-a'],
            timestamp: t0,
          ),
        ],
      );
      expect(
        failedFresh.stallAt(now: t0.add(const Duration(seconds: 1)))?.kind,
        SwarmStallKind.memberFailed,
      );

      final explicitFresh = SwarmSnapshot(
        swarmId: 's-explicit-fresh',
        title: 'Explicit',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 1,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
          ),
        ],
        messages: [
          SwarmMessage(
            seq: 1,
            agent: 'monitor',
            text: '@coordinator [stall] Parked.',
            mentions: const ['coordinator'],
            timestamp: t0,
          ),
        ],
      );
      expect(
        explicitFresh.stallAt(now: t0.add(const Duration(seconds: 1)))?.kind,
        SwarmStallKind.explicitStall,
      );
    });

    test(
      'excludes stopped workers and stopped coordinator from stall diagnosis',
      () {
        final stoppedAll = SwarmSnapshot(
          swarmId: 's-stopped-all',
          title: 'Stopped',
          members: const [
            SwarmMember(
              name: 'coordinator',
              conversationId: 'c0',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.stopped,
              lastReadSeq: 1,
            ),
            SwarmMember(
              name: 'worker-a',
              conversationId: 'c1',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.stopped,
              lastReadSeq: 1,
              failure: 'old error',
            ),
          ],
          messages: const [
            SwarmMessage(
              seq: 1,
              agent: 'coordinator',
              kind: 'brief',
              text: '@worker-a Work.',
              mentions: ['worker-a'],
            ),
          ],
        );
        expect(stoppedAll.stall, isNull);

        final stoppedPeer = SwarmSnapshot(
          swarmId: 's-stopped-peer',
          title: 'Stopped peer',
          members: const [
            SwarmMember(
              name: 'coordinator',
              conversationId: 'c0',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.waiting,
              lastReadSeq: 2,
            ),
            SwarmMember(
              name: 'worker-stopped',
              conversationId: 'c1',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.stopped,
              lastReadSeq: 1,
            ),
            SwarmMember(
              name: 'worker-live',
              conversationId: 'c2',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.waiting,
              lastReadSeq: 2,
              lastPostSeq: 2,
            ),
          ],
          messages: const [
            SwarmMessage(
              seq: 1,
              agent: 'coordinator',
              kind: 'brief',
              text: '@worker-stopped Work.',
              mentions: ['worker-stopped'],
            ),
            SwarmMessage(seq: 2, agent: 'worker-live', text: 'All good.'),
          ],
        );
        expect(stoppedPeer.stall, isNull);

        final stoppedCoord = SwarmSnapshot(
          swarmId: 's-stopped-coord',
          title: 'Stopped coord',
          members: const [
            SwarmMember(
              name: 'coordinator',
              conversationId: 'c0',
              role: SwarmMemberRole.coordinator,
              status: SwarmMemberStatus.stopped,
              lastReadSeq: 1,
            ),
            SwarmMember(
              name: 'worker-a',
              conversationId: 'c1',
              role: SwarmMemberRole.worker,
              status: SwarmMemberStatus.waiting,
              lastReadSeq: 2,
              lastPostSeq: 2,
            ),
          ],
          messages: const [
            SwarmMessage(
              seq: 1,
              agent: 'coordinator',
              kind: 'brief',
              text: '@worker-a Work.',
              mentions: ['worker-a'],
            ),
            SwarmMessage(seq: 2, agent: 'worker-a', text: 'Finished.'),
          ],
        );
        expect(stoppedCoord.stall, isNull);
      },
    );

    test('detects @all handoffs and out-of-order unanswered mentions without early break', () {
      final atAll = SwarmSnapshot(
        swarmId: 's-all',
        title: 'Broadcast',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 5,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 5,
            lastPostSeq: 5,
          ),
          SwarmMember(
            name: 'worker-b',
            conversationId: 'c2',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 5,
            lastPostSeq: 2,
          ),
        ],
        messages: const [
          SwarmMessage(
            seq: 4,
            agent: 'coordinator',
            text: '@all Please confirm readiness.',
            isAll: true,
          ),
          SwarmMessage(seq: 5, agent: 'worker-a', text: 'Ready.'),
        ],
      );
      expect(atAll.stall?.kind, SwarmStallKind.unansweredMention);
      expect(atAll.stall?.refSeq, 4);
      expect(atAll.stall?.members, ['worker-b']);

      // Out-of-order messages where a lower-seq [done] sits after a higher-seq
      // unanswered mention: must continue scanning instead of breaking early.
      final outOfOrder = SwarmSnapshot(
        swarmId: 's-ooo',
        title: 'OOO',
        members: const [
          SwarmMember(
            name: 'coordinator',
            conversationId: 'c0',
            role: SwarmMemberRole.coordinator,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 14,
          ),
          SwarmMember(
            name: 'worker-a',
            conversationId: 'c1',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 15,
            lastPostSeq: 15,
          ),
          SwarmMember(
            name: 'worker-b',
            conversationId: 'c2',
            role: SwarmMemberRole.worker,
            status: SwarmMemberStatus.waiting,
            lastReadSeq: 15,
            lastPostSeq: 10,
          ),
        ],
        messages: const [
          SwarmMessage(
            seq: 15,
            agent: 'worker-a',
            text: '@worker-b Please verify.',
            mentions: ['worker-b'],
          ),
          SwarmMessage(
            seq: 14,
            agent: 'worker-a',
            text: '@coordinator [done] Part A complete.',
            mentions: ['coordinator'],
          ),
        ],
      );
      expect(outOfOrder.stall?.kind, SwarmStallKind.unansweredMention);
      expect(outOfOrder.stall?.refSeq, 15);
      expect(outOfOrder.stall?.members, ['worker-b']);
    });
  });
}

class _SwarmUpdateTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) => _out.add(message);

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] != 'control_request') return;
    final request = (message['request'] as Map).cast<String, Object?>();
    final payload = request['subtype'] == 'initialize'
        ? <String, Object?>{
            'commands': const <Object?>[],
            'models': const [
              {
                'value': 'sonnet',
                'displayName': 'Sonnet',
                'description': 'Claude Sonnet',
              },
            ],
            'current_permission_mode': 'default',
          }
        : const <String, Object?>{};
    push({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': payload,
      },
    });
  }

  @override
  void close() {
    if (!_out.isClosed) _out.close();
  }

  @override
  Future<void> get exited async {}
}
