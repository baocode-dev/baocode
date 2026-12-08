import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart' as acp;
import 'package:bao_remote/acp.dart' show AcpProcessTransport;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart' show AgyRuntime;
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/composer_mock_data.dart';
import 'package:baocode/kernel/antigravity/acp_to_claude.dart';
import 'package:baocode/kernel/antigravity/agy_transport_io.dart';
import 'package:baocode/kernel/acp/acp_connection.dart' show AcpTransport;
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/swarm/swarm_watcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('SwarmModel & parsers', () {
    test('usage fingerprints do not retain large tool payloads', () {
      final accumulator = acp.WorkerTranscriptAccumulator();
      accumulator.addLine(
        jsonEncode({
          'step_index': 1,
          'source': 'MODEL',
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'created_at': '2026-12-08T10:00:00Z',
          'input_tokens': 100,
          'output_tokens': 12,
          'tool_calls': [
            {
              'name': 'write_file',
              'args': {'Content': 'x' * 100000},
            },
          ],
        }),
      );
      final fingerprint = accumulator.usageEntries.single.fingerprint!;
      expect(fingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(fingerprint, isNot(contains('Content')));
    });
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

    test('keeps real fork/mode/model metadata and ancestry cycle guards', () {
      final membersJson = jsonEncode({
        'members': {
          'coordinator': {
            'conversation_id': 'c0',
            'role': 'coordinator',
            'wake_mode': 'mentions',
          },
          'reader': {
            'conversation_id': 'c1',
            'role': 'worker',
            'wake_mode': 'mentions',
            'applied_model': 'flash-applied',
            'desired_model': 'flash-requested',
            'mode': 'plan',
            'effort': 'low',
            'channels': ['docs'],
          },
          'reviewer': {
            'conversation_id': 'c2',
            'role': 'worker',
            'wake_mode': 'mentions',
          },
          'helper': {
            'conversation_id': 'c5',
            'role': 'worker',
            'wake_mode': 'mentions',
            'added_by': 'reviewer',
            'fork': 'coordinator',
            'applied_model': 'sonnet-applied',
            'desired_model': 'sonnet-requested',
          },
          'desired-only': {
            'conversation_id': 'c6',
            'role': 'worker',
            'wake_mode': 'mentions',
            'desired_model': 'not-running',
          },
          'cycle-a': {
            'conversation_id': 'c3',
            'role': 'worker',
            'wake_mode': 'mentions',
            'parent': 'cycle-b',
          },
          'cycle-b': {
            'conversation_id': 'c4',
            'role': 'worker',
            'wake_mode': 'mentions',
            'parent': 'cycle-a',
          },
        },
      });
      final board = [
        jsonEncode({
          'seq': 1,
          'agent': 'reader',
          'text': '@helper please check #1',
        }),
      ].join('\n');
      final snapshot = buildSwarmSnapshot(
        swarmId: 's',
        membersJson: membersJson,
        boardJsonl: board,
      );
      expect(snapshot, isNotNull);
      final reader = snapshot!.memberNamed('reader')!;
      final helper = snapshot.memberNamed('helper')!;
      expect(reader.model, 'flash-applied');
      expect(reader.appliedModel, 'flash-applied');
      expect(reader.desiredModel, 'flash-requested');
      expect(reader.mode, 'plan');
      expect(reader.effort, 'low');
      expect(reader.channels, ['docs']);
      expect(helper.fork, 'coordinator');
      // Fork names a context source; only parent creates a hierarchy edge.
      expect(helper.parent, 'reviewer');
      expect(snapshot.parentOf(helper)?.name, 'reviewer');
      expect(snapshot.childrenOf('reviewer').map((m) => m.name), ['helper']);
      expect(snapshot.childrenOf('coordinator'), isEmpty);
      expect(snapshot.memberDepth(helper), 1);
      // A desired model alone is not evidence of an applied model.
      expect(snapshot.memberNamed('desired-only')!.model, isNull);
      expect(snapshot.memberNamed('desired-only')!.desiredModel, 'not-running');
      // A cycle from real roster fields is bounded, not an infinite loop.
      expect(snapshot.memberDepth(snapshot.memberNamed('cycle-a')!), 1);
      // The direct parent is still real; only the walk is cut short.
      expect(
        snapshot.parentOf(snapshot.memberNamed('cycle-a')!)?.name,
        'cycle-b',
      );
      expect(
        snapshot.parentOf(
          snapshot.memberNamed('cycle-b')!,
          visited: {'cycle-a', 'cycle-b'},
        ),
        isNull,
      );

      final roundTrip = acp.SwarmSnapshot.fromJson(snapshot.toJson());
      final roundTripHelper = roundTrip.memberNamed('helper')!;
      expect(roundTripHelper.fork, 'coordinator');
      expect(roundTripHelper.parent, 'reviewer');
      expect(roundTripHelper.appliedModel, 'sonnet-applied');
      expect(roundTripHelper.desiredModel, 'sonnet-requested');
      expect(roundTrip.memberNamed('reader')!.mode, 'plan');
    });

    test(
      'resolves real added_by hierarchy and verified native fork provenance',
      () {
        final line = jsonEncode({
          'step_index': 13,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'tool_calls': [
            {
              'name': 'swarm',
              'args': {
                'action': '"add"',
                'brief': '"Confirm the goal"',
                'fork': '"coordinator"',
                'model': '"claude-sonnet-5-5-low"',
                'name': '"context-checker"',
              },
            },
          ],
        });
        final call = acp.parseSwarmForkCall(line, 'one-reader');
        expect(call, isNotNull);
        expect(call!.target, 'context-checker');
        expect(call.fork, 'coordinator');
        expect(call.caller, 'one-reader');

        final acc = acp.WorkerTranscriptAccumulator()..addLine(line);
        expect(
          acc.buildSummary().forkCalls['context-checker']!.fork,
          'coordinator',
        );

        final membersJson = jsonEncode({
          'members': {
            'coordinator': {
              'conversation_id': 'c0',
              'role': 'coordinator',
              'desired_model': 'gemini-4-neon-low',
              'applied_model': 'gemini-4-neon-low',
              'workspace_mode': 'inherit',
              'wake_mode': 'mentions',
            },
            'one-reader': {
              'conversation_id': 'c1',
              'role': 'worker',
              'desired_model': 'claude-sonnet-5-5-low',
              'applied_model': 'claude-sonnet-5-5-low',
              'workspace_mode': 'inherit',
              'wake_mode': 'mentions',
            },
            'context-checker': {
              'conversation_id': 'c2',
              'role': 'worker',
              'added_by': 'one-reader',
              'desired_model': 'claude-sonnet-5-5-low',
              'applied_model': 'claude-sonnet-5-5-low',
              'workspace_mode': 'inherit',
              'wake_mode': 'mentions',
            },
          },
        });
        final snapshot = acp.buildSwarmSnapshot(
          swarmId: 's',
          membersJson: membersJson,
          boardJsonl: '',
          forkEvidence: {'context-checker': call},
        )!;
        final helper = snapshot.memberNamed('context-checker')!;
        expect(helper.parent, 'one-reader');
        expect(helper.fork, 'coordinator');
        expect(snapshot.parentOf(helper)?.name, 'one-reader');
        expect(snapshot.childrenOf('coordinator'), isEmpty);
        expect(helper.desiredModel, 'claude-sonnet-5-5-low');
        expect(helper.appliedModel, 'claude-sonnet-5-5-low');
      },
    );

    test('ignores inherited fork calls and ambiguous text as provenance', () {
      // A forked worker transcript inherits the source's add calls. The
      // caller here is not the roster-added_by, so it must not overwrite the
      // hierarchy or claim a native fork.
      final inherited = acp.parseSwarmForkCall(
        jsonEncode({
          'step_index': 5,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'tool_calls': [
            {
              'name': 'swarm',
              'args': {
                'action': '"add"',
                'name': '"one-reader"',
                'fork': '"coordinator"',
              },
            },
          ],
        }),
        'context-checker',
      )!;
      final plain = acp.parseSwarmForkCall(
        jsonEncode({
          'type': 'GENERIC',
          'content': 'swarm{action:"add", name:"helper", fork:"reader"}',
        }),
        'coordinator',
      );
      expect(plain, isNull);

      final snapshot = acp.buildSwarmSnapshot(
        swarmId: 's',
        membersJson: jsonEncode({
          'members': {
            'coordinator': {'conversation_id': 'c0', 'role': 'coordinator'},
            'one-reader': {
              'conversation_id': 'c1',
              'role': 'worker',
              'added_by': 'coordinator',
              'desired_model': 'wanted',
            },
            'context-checker': {
              'conversation_id': 'c2',
              'role': 'worker',
              'added_by': 'one-reader',
            },
          },
        }),
        boardJsonl: '',
        forkEvidence: {'one-reader': inherited},
      )!;
      expect(snapshot.memberNamed('one-reader')!.fork, isNull);
      expect(snapshot.memberNamed('one-reader')!.parent, 'coordinator');
      expect(snapshot.memberNamed('context-checker')!.fork, isNull);
      // A desired model alone never becomes an applied/effective model.
      expect(snapshot.memberNamed('one-reader')!.model, isNull);
      expect(snapshot.memberNamed('one-reader')!.desiredModel, 'wanted');
    });

    test('native swarm tool inputs keep fork, channels, mode and effort', () {
      final add = AcpToolCall('add')
        ..merge({
          'name': 'swarm',
          'rawInput': {
            'action': 'add',
            'name': 'helper',
            'brief': 'Verify the docs',
            'fork': 'reader',
            'channels': ['docs'],
            'model': 'flash',
            'mode': 'plan',
            'effort': 'low',
          },
        });
      final use = claudeToolUse(add);
      expect(use.input['fork'], 'reader');
      expect(use.input['channels'], ['docs']);
      expect(use.input['mode'], 'plan');
      expect(use.input['effort'], 'low');
      expect(use.input['model'], 'flash');

      final plain = AcpToolCall('plain')
        ..merge({
          'name': 'swarm',
          'rawInput': {'action': 'status'},
        });
      expect(claudeToolUse(plain).input, {'action': 'status'});
    });

    test('maps Antigravity swarm ACP tools cleanly to Claude tools', () {
      final addCall = AcpToolCall('c1')
        ..merge({
          'name': 'swarm',
          'kind': 'other',
          'rawInput': {
            'action': 'add',
            'name': 'parser',
            'brief': 'Own parser.dart',
            'workspace': 'share',
          },
        });
      final mappedAdd = claudeToolUse(addCall);
      expect(mappedAdd.name, 'Swarm');
      expect(mappedAdd.input['action'], 'add');
      expect(mappedAdd.input['name'], 'parser');

      final postCall = AcpToolCall('c2')
        ..merge({
          'name': 'post_message',
          'kind': 'other',
          'rawInput': {'text': '@verifier check #3'},
        });
      final mappedPost = claudeToolUse(postCall);
      expect(mappedPost.name, 'SendMessage');
      expect(mappedPost.input['message'], '@verifier check #3');

      final waitCall = AcpToolCall('c3')
        ..merge({
          'name': 'swarm_wait',
          'kind': 'other',
          'rawInput': {'since': 3, 'mentions_only': true},
        });
      final mappedWait = claudeToolUse(waitCall);
      expect(mappedWait.name, 'SwarmBoard');
      expect(mappedWait.input['action'], 'wait');
      expect(mappedWait.input['since'], 3);
    });

    test('SwarmWatcher emits snapshot when swarm files appear on disk', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-watch-test-');
      addTearDown(() => tmp.delete(recursive: true));
      final swarmId = '11111111-2222-3333-4444-555555555555';
      final received = <SwarmSnapshot>[];
      final watcher = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(milliseconds: 50),
        onSnapshot: received.add,
      )..start();
      addTearDown(watcher.dispose);

      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      );
      await swarmDir.create(recursive: true);
      await File(p.join(swarmDir.path, 'members.json')).writeAsString(
        jsonEncode({
          'title': 'Live Watch Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      await File(p.join(swarmDir.path, 'board.jsonl')).writeAsString(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': '@all starting', 'time': '2026-11-28 18:45:00'})}\n',
      );
      watcher.checkNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(received, isNotEmpty);
      expect(received.last.title, 'Live Watch Swarm');
      expect(received.last.messages.length, 1);
    });

    test('SwarmWatcher incrementally parses appended transcripts, partial lines, truncation, and state overrides', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-inc-test-');
      addTearDown(() => tmp.delete(recursive: true));
      const swarmId = 'swarm-inc-coord';
      const workerConvId = 'swarm-inc-worker-1';

      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final workerLogsDir = Directory(
        p.join(tmp.path, workerConvId, '.system_generated', 'logs'),
      )..createSync(recursive: true);

      final membersFile = File(p.join(swarmDir.path, 'members.json'));
      final boardFile = File(p.join(swarmDir.path, 'board.jsonl'));
      final transcriptFile = File(
        p.join(workerLogsDir.path, 'transcript.jsonl'),
      );

      membersFile.writeAsStringSync(
        jsonEncode({
          'title': 'Incremental Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'mentions',
              'killed': false,
            },
            'worker-1': {
              'conversation_id': workerConvId,
              'role': 'worker',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      boardFile.writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': '@worker-1 start', 'kind': 'brief'})}\n',
      );

      final step1 = jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'input_tokens': 100,
        'output_tokens': 25,
        'tool_calls': [
          {
            'name': 'read_file',
            'args': {'Path': '"/repo/a.dart"'},
          },
        ],
      });
      final step2 = jsonEncode({
        'step_index': 2,
        'type': 'GENERIC',
        'status': 'DONE',
        'content': 'file body ok',
      });
      final step3 = jsonEncode({
        'step_index': 3,
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'input_tokens': 200,
        'output_tokens': 50,
        'content': 'All done!',
        'tool_calls': const <Object>[],
      });

      // Write step 1 + a half-written step 2 (no trailing newline yet).
      transcriptFile.writeAsStringSync('$step1\n${step2.substring(0, 15)}');

      final received = <SwarmSnapshot>[];
      final watcher = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: received.add,
      )..start();
      addTearDown(watcher.dispose);

      expect(received, hasLength(1));
      var w1 = received.last.memberNamed('worker-1')!;
      expect(w1.status, SwarmMemberStatus.working);
      expect(w1.stepsCount, 1);
      expect(w1.totalTokens, 125);
      expect(w1.steps, hasLength(1));
      expect(w1.steps.single.detail, isNull);

      // Idle checkNow() with no disk changes must short-circuit with no emit.
      watcher.checkNow();
      expect(received, hasLength(1));

      // Finish writing step 2 (still without trailing newline) -> visible immediately.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transcriptFile.writeAsStringSync(
        step2.substring(15),
        mode: FileMode.append,
      );
      watcher.checkNow();
      expect(received, hasLength(2));
      w1 = received.last.memberNamed('worker-1')!;
      expect(w1.steps, hasLength(1));
      expect(w1.steps.single.detail, 'file body ok');

      // Append newline + step 3 + a new board message.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transcriptFile.writeAsStringSync('\n$step3\n', mode: FileMode.append);
      boardFile.writeAsStringSync(
        '${jsonEncode({'seq': 2, 'agent': 'worker-1', 'text': '@coordinator [done] finished'})}\n',
        mode: FileMode.append,
      );
      watcher.checkNow();
      expect(received, hasLength(3));
      w1 = received.last.memberNamed('worker-1')!;
      expect(w1.status, SwarmMemberStatus.waiting);
      expect(w1.stepsCount, 2);
      expect(w1.totalTokens, 375);
      expect(w1.steps, hasLength(2));
      expect(w1.steps.last.kind, 'reply');
      expect(received.last.messages, hasLength(2));

      // markStopped transitions immediately without disk change.
      watcher.markStopped('worker-1', const Duration(seconds: 5));
      watcher.checkNow();
      expect(received, hasLength(4));
      expect(
        received.last.memberNamed('worker-1')!.status,
        SwarmMemberStatus.stopped,
      );

      // Truncate/rewrite transcript smaller -> resets accumulator cleanly.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      transcriptFile.writeAsStringSync('$step1\n');
      watcher.updateActiveSince(
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      watcher.checkNow();
      expect(received, hasLength(5));
      w1 = received.last.memberNamed('worker-1')!;
      expect(w1.stepsCount, 1);
      expect(w1.totalTokens, 125);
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

    test('SwarmWatcher.startAsync cold-loads off isolate and reuses cached disk state on reopen', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-async-test-');
      addTearDown(() => tmp.delete(recursive: true));
      const swarmId = 'swarm-async-coord';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
        jsonEncode({
          'title': 'Async Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      File(p.join(swarmDir.path, 'board.jsonl')).writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': '@all ready'})}\n',
      );

      final first = <SwarmSnapshot>[];
      final ready = Completer<void>();
      final watcher1 = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: (snap) {
          first.add(snap);
          if (!ready.isCompleted) ready.complete();
        },
      )..startAsync();
      await ready.future.timeout(const Duration(seconds: 5));
      expect(first, hasLength(1));
      expect(first.single.title, 'Async Swarm');
      expect(first.single.messages, hasLength(1));
      watcher1.dispose();

      // Reopening the same swarm hits the warm disk cache immediately.
      final reopened = <SwarmSnapshot>[];
      final watcher2 = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: reopened.add,
      )..startAsync();
      addTearDown(watcher2.dispose);
      expect(reopened, hasLength(1));
      expect(reopened.single.title, 'Async Swarm');
      expect(reopened.single.messages, hasLength(1));
    });

    test('summarizeWorkerTranscript includes cache_read_tokens and SwarmWatcher emits incremental worker usage', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-usage-');
      addTearDown(() => tmp.delete(recursive: true));
      addTearDown(acp.SwarmWatcher.clearDiskCache);

      const swarmId = 'swarm-usage-coord';
      const backendConv = 'swarm-usage-backend';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final coordLogs = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'logs'),
      )..createSync(recursive: true);
      final backendLogs = Directory(
        p.join(tmp.path, backendConv, '.system_generated', 'logs'),
      )..createSync(recursive: true);

      File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
        jsonEncode({
          'title': 'Usage Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'model': 'gemini-4-neon-high',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
            'backend': {
              'conversation_id': backendConv,
              'role': 'worker',
              'model': 'gemini-4-carbon-medium',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      File(p.join(swarmDir.path, 'board.jsonl')).writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'kind': 'brief', 'text': '@backend build backend'})}\n',
      );
      // Coordinator transcript must never be emitted via onWorkerUsage.
      File(p.join(coordLogs.path, 'transcript.jsonl')).writeAsStringSync(
        '${jsonEncode({'step_index': 1, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-04T08:00:00Z', 'model': 'gemini-4-neon-high', 'input_tokens': 5000, 'cache_read_tokens': 10000, 'output_tokens': 200, 'content': 'Dispatching.'})}\n',
      );
      final backendTranscript = File(
        p.join(backendLogs.path, 'transcript.jsonl'),
      );
      backendTranscript.writeAsStringSync(
        '${jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'created_at': '2026-12-04T08:00:05Z',
          'model': 'gemini-4-carbon-medium',
          'input_tokens': 2000,
          'cache_read_tokens': 30000,
          'output_tokens': 150,
          'tool_calls': [
            {
              'name': 'read_file',
              'args': {'Path': '/p/a.dart'},
            },
          ],
        })}\n',
      );

      final summary = summarizeWorkerTranscript(
        backendTranscript.readAsStringSync(),
      );
      expect(summary.totalTokens, 2000 + 30000 + 150);
      expect(summary.steps.single.cacheReadTokens, 30000);

      final emitted = <SwarmWorkerUsageEvent>[];
      final snapshots = <SwarmSnapshot>[];
      final watcher = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: snapshots.add,
        onWorkerUsage: emitted.addAll,
      )..start();
      addTearDown(watcher.dispose);

      expect(snapshots, hasLength(1));
      expect(
        snapshots.single.memberNamed('backend')!.totalTokens,
        2000 + 30000 + 150,
      );
      expect(emitted, hasLength(1));
      expect(emitted.single.memberName, 'backend');
      expect(emitted.single.conversationId, backendConv);
      expect(emitted.single.brief, '@backend build backend');
      expect(emitted.single.usage.stepIndex, 1);
      expect(emitted.single.usage.inputTokens, 2000);
      expect(emitted.single.usage.cacheReadTokens, 30000);
      expect(emitted.single.usage.outputTokens, 150);

      // Re-polling without new lines or reopening watcher does not re-emit.
      watcher.checkNow();
      expect(emitted, hasLength(1));

      // Appending a second step emits only the new step.
      backendTranscript.writeAsStringSync(
        '${jsonEncode({'step_index': 3, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-04T08:00:20Z', 'model': 'gemini-4-carbon-medium', 'input_tokens': 500, 'cache_read_tokens': 32150, 'output_tokens': 80, 'content': 'Done'})}\n',
        mode: FileMode.append,
      );
      watcher.checkNow();
      expect(emitted, hasLength(2));
      expect(emitted.last.usage.stepIndex, 3);
      expect(emitted.last.usage.cacheReadTokens, 32150);

      // Reopening on warm cache does not re-emit already reported steps.
      watcher.dispose();
      final reopenedEmitted = <SwarmWorkerUsageEvent>[];
      final watcher2 = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: (_) {},
        onWorkerUsage: reopenedEmitted.addAll,
      )..start();
      addTearDown(watcher2.dispose);
      expect(reopenedEmitted, isEmpty);

      // Simulating a cold process restart (cleared cache) with recordUsageSince
      // skips historical steps and emits only steps created at/after cutoff.
      watcher2.dispose();
      acp.SwarmWatcher.clearDiskCache();
      final resumedEmitted = <SwarmWorkerUsageEvent>[];
      final watcher3 = SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        recordUsageSince: DateTime.parse('2026-12-04T08:01:00Z'),
        onSnapshot: (_) {},
        onWorkerUsage: resumedEmitted.addAll,
      )..start();
      addTearDown(watcher3.dispose);
      expect(resumedEmitted, isEmpty);

      backendTranscript.writeAsStringSync(
        '${jsonEncode({'step_index': 5, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-04T08:01:05Z', 'model': 'gemini-4-carbon-medium', 'input_tokens': 300, 'cache_read_tokens': 33000, 'output_tokens': 60, 'content': 'Follow-up done'})}\n',
        mode: FileMode.append,
      );
      watcher3.checkNow();
      expect(resumedEmitted, hasLength(1));
      expect(resumedEmitted.single.usage.stepIndex, 5);
      expect(resumedEmitted.single.usage.cacheReadTokens, 33000);
    });

    test('SwarmWatcher emits metadata-only changes without rescanning an unchanged transcript', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-metadata-');
      addTearDown(() => tmp.delete(recursive: true));
      addTearDown(acp.SwarmWatcher.clearDiskCache);
      const swarmId = 'swarm-metadata-coord';
      const workerConv = 'swarm-metadata-worker';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final logsDir = Directory(
        p.join(tmp.path, workerConv, '.system_generated', 'logs'),
      )..createSync(recursive: true);
      final membersFile = File(p.join(swarmDir.path, 'members.json'));
      final transcript = File(p.join(logsDir.path, 'transcript.jsonl'));
      void writeRoster({
        required String desiredModel,
        required String appliedModel,
        required String parent,
        required String fork,
      }) {
        membersFile.writeAsStringSync(
          jsonEncode({
            'title': 'Metadata Swarm',
            'members': {
              'coordinator': {
                'conversation_id': swarmId,
                'role': 'coordinator',
                'phase': 'RUNNING',
                'wake_mode': 'mentions',
              },
              'worker': {
                'conversation_id': workerConv,
                'role': 'worker',
                'added_by': parent,
                'desired_model': desiredModel,
                'applied_model': appliedModel,
                'workspace_mode': 'share',
                'channels': ['docs'],
                'wake_mode': 'mentions',
                'fork': fork,
              },
            },
          }),
        );
      }

      writeRoster(
        desiredModel: 'model-requested',
        appliedModel: 'model-applied',
        parent: 'coordinator',
        fork: 'reader',
      );
      final forkLine = jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'tool_calls': [
          {
            'name': 'swarm',
            'args': {
              'action': '"add"',
              'name': '"worker"',
              'fork': '"coordinator"',
            },
          },
        ],
      });
      final usageLine = jsonEncode({
        'step_index': 2,
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'created_at': '2026-12-08T12:45:46Z',
        'model': 'per-call-model',
        'input_tokens': 100,
        'cache_read_tokens': 200,
        'output_tokens': 50,
      });
      transcript.writeAsStringSync('$forkLine\n$usageLine\n');

      final snapshots = <SwarmSnapshot>[];
      final emitted = <acp.SwarmWorkerUsageEvent>[];
      final watcher = acp.SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: snapshots.add,
        onWorkerUsage: emitted.addAll,
      )..start();
      addTearDown(watcher.dispose);

      expect(snapshots, hasLength(1));
      // Without an exact inherited source fingerprint, calls are reported.
      expect(emitted, hasLength(1));
      expect(emitted.single.usage.stepIndex, 2);
      transcript.writeAsStringSync(
        '${jsonEncode({'step_index': 3, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-08T12:45:50Z', 'model': 'per-call-model', 'input_tokens': 10, 'cache_read_tokens': 20, 'output_tokens': 5})}\n',
        mode: FileMode.append,
      );
      watcher.checkNow();
      expect(emitted, hasLength(2));
      expect(emitted.last.usage.stepIndex, 3);
      expect(emitted.last.usage.model, 'per-call-model');
      // A desired model is not falsely reported as applied.
      final firstSnapshot = snapshots.first.memberNamed('worker')!;
      expect(firstSnapshot.model, 'model-applied');
      expect(firstSnapshot.desiredModel, 'model-requested');
      expect(firstSnapshot.parent, 'coordinator');
      // The roster's explicit fork field wins; the structured call is
      // resolved only when no explicit fork is present.
      expect(firstSnapshot.fork, 'reader');

      watcher.checkNow();
      expect(snapshots, hasLength(2));
      // Metadata-only changes emit even when no transcript bytes changed.
      writeRoster(
        desiredModel: 'model-requested',
        appliedModel: 'model-applied',
        parent: 'coordinator',
        fork: 'coordinator',
      );
      watcher.checkNow();
      expect(snapshots, hasLength(3));
      expect(snapshots.last.memberNamed('worker')!.fork, 'coordinator');
      expect(emitted, hasLength(2));
      watcher.checkNow();
      expect(snapshots, hasLength(3));
    });

    test('suppresses only exact inherited fork prefix and keeps child calls after creation', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-fork-usage-');
      addTearDown(() => tmp.delete(recursive: true));
      addTearDown(acp.SwarmWatcher.clearDiskCache);
      const swarmId = 'swarm-fork-usage-coord';
      const sourceConv = 'swarm-fork-usage-source';
      const childConv = 'swarm-fork-usage-child';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final sourceLogs = Directory(
        p.join(tmp.path, sourceConv, '.system_generated', 'logs'),
      )..createSync(recursive: true);
      final childLogs = Directory(
        p.join(tmp.path, childConv, '.system_generated', 'logs'),
      )..createSync(recursive: true);

      String usageLine(int step, String at, String model) => jsonEncode({
        'step_index': step,
        'source': 'MODEL',
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'created_at': at,
        'model': model,
        'input_tokens': 100 + step,
        'cache_read_tokens': 200 + step,
        'output_tokens': 10 + step,
        'tool_calls': [
          {
            'name': 'read_file',
            'args': {'Path': '"/repo/a.dart"'},
          },
        ],
      });
      final inherited1 = usageLine(1, '2026-12-08T12:45:04Z', 'source-model');
      final inherited2 = usageLine(2, '2026-12-08T12:45:09Z', 'source-model');
      final inherited3 = usageLine(4, '2026-12-08T12:45:31Z', 'source-model');
      final forkCall = jsonEncode({
        'step_index': 5,
        'source': 'MODEL',
        'type': 'PLANNER_RESPONSE',
        'status': 'DONE',
        'created_at': '2026-12-08T12:45:46Z',
        'tool_calls': [
          {
            'name': 'swarm',
            'args': {
              'action': '"add"',
              'name': '"child"',
              'fork': '"coordinator"',
            },
          },
        ],
      });
      final own = usageLine(6, '2026-12-08T12:45:50Z', 'child-model');

      File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
        jsonEncode({
          'title': 'Fork Usage Swarm',
          'members': {
            'coordinator': {
              'conversation_id': sourceConv,
              'role': 'coordinator',
              'wake_mode': 'mentions',
            },
            'child': {
              'conversation_id': childConv,
              'role': 'worker',
              'added_by': 'coordinator',
              'wake_mode': 'mentions',
            },
          },
        }),
      );
      File(
        p.join(sourceLogs.path, 'transcript.jsonl'),
      ).writeAsStringSync('$inherited1\n$inherited2\n$inherited3\n$forkCall\n');
      final childFile = File(p.join(childLogs.path, 'transcript.jsonl'))
        ..writeAsStringSync('$inherited1\n$inherited2\n$own\n$inherited3');

      final emitted = <acp.SwarmWorkerUsageEvent>[];
      final watcher = acp.SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: (_) {},
        onWorkerUsage: emitted.addAll,
      )..start();
      addTearDown(watcher.dispose);

      // Two preloaded inherited calls and one inherited trailing line are
      // withheld; the child's own preloaded call is still billed.
      expect(emitted, hasLength(1));
      expect(emitted.single.usage.stepIndex, 6);
      expect(emitted.single.usage.model, 'child-model');
      expect(acp.SwarmWatcher.suppressedForkUsageCount, 3);

      final own2 = usageLine(7, '2026-12-08T12:45:52Z', 'child-model');
      childFile.writeAsStringSync('\n$own2\n', mode: FileMode.append);
      watcher.checkNow();
      expect(emitted, hasLength(2));
      expect(emitted.last.usage.stepIndex, 7);

      watcher.dispose();
      final reopened = <acp.SwarmWorkerUsageEvent>[];
      final watcher2 = acp.SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: (_) {},
        onWorkerUsage: reopened.addAll,
      )..start();
      addTearDown(watcher2.dispose);
      expect(reopened, isEmpty);
    });

    test(
      'uses fork source rather than transcript caller for inherited usage',
      () async {
        final tmp = await Directory.systemTemp.createTemp('swarm-fork-source-');
        addTearDown(() => tmp.delete(recursive: true));
        addTearDown(acp.SwarmWatcher.clearDiskCache);
        const swarmId = 'swarm-fork-source-coord';
        const sourceConv = 'swarm-fork-source-source';
        const callerConv = 'swarm-fork-source-caller';
        const childConv = 'swarm-fork-source-child';
        final swarmDir = Directory(
          p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
        )..createSync(recursive: true);
        for (final conv in [sourceConv, callerConv, childConv]) {
          Directory(p.join(tmp.path, conv, '.system_generated', 'logs'))
              .createSync(recursive: true);
        }

        String usageLine({
          required int step,
          required String at,
          required String model,
          required int tokens,
        }) => jsonEncode({
          'step_index': step,
          'source': 'MODEL',
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'created_at': at,
          'model': model,
          'input_tokens': tokens,
          'cache_read_tokens': tokens * 10,
          'output_tokens': tokens ~/ 10,
          'tool_calls': [
            {
              'name': 'read_file',
              'args': {'Path': '"/repo/source.dart"'},
            },
          ],
        });
        // This call exists in the coordinator source and is copied verbatim
        // into the forked child. The caller has a different history.
        final sourceInherited = usageLine(
          step: 1,
          at: '2026-12-08T12:45:04Z',
          model: 'coordinator-model',
          tokens: 900,
        );
        final callerOwn = usageLine(
          step: 1,
          at: '2026-12-08T12:45:22Z',
          model: 'caller-model',
          tokens: 700,
        );
        final forkCall = jsonEncode({
          'step_index': 2,
          'source': 'MODEL',
          'type': 'PLANNER_RESPONSE',
          'status': 'DONE',
          'created_at': '2026-12-08T12:45:46Z',
          'tool_calls': [
            {
              'name': 'swarm',
              'args': {
                'action': '"add"',
                'name': '"helper"',
                'fork': '"coordinator"',
              },
            },
          ],
        });
        final childOwn = usageLine(
          step: 9,
          at: '2026-12-08T12:45:50Z',
          model: 'child-model',
          tokens: 100,
        );

        File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
          jsonEncode({
            'title': 'Fork Source Swarm',
            'members': {
              'coordinator': {
                'conversation_id': sourceConv,
                'role': 'coordinator',
                'wake_mode': 'mentions',
              },
              'one-reader': {
                'conversation_id': callerConv,
                'role': 'worker',
                'wake_mode': 'mentions',
              },
              'helper': {
                'conversation_id': childConv,
                'role': 'worker',
                'added_by': 'one-reader',
                'wake_mode': 'mentions',
              },
            },
          }),
        );
        File(
          p.join(
            tmp.path,
            sourceConv,
            '.system_generated',
            'logs',
            'transcript.jsonl',
          ),
        ).writeAsStringSync('$sourceInherited\n');
        File(
          p.join(
            tmp.path,
            callerConv,
            '.system_generated',
            'logs',
            'transcript.jsonl',
          ),
        ).writeAsStringSync('$callerOwn\n$forkCall\n');
        // Native fork transcript carries coordinator history, not the caller's.
        File(
          p.join(
            tmp.path,
            childConv,
            '.system_generated',
            'logs',
            'transcript.jsonl',
          ),
        ).writeAsStringSync('$sourceInherited\n$childOwn\n');

        final emitted = <acp.SwarmWorkerUsageEvent>[];
        final snapshots = <acp.SwarmSnapshot>[];
        final watcher = acp.SwarmWatcher(
          brainDir: tmp.path,
          swarmId: swarmId,
          pollInterval: const Duration(hours: 1),
          onSnapshot: snapshots.add,
          onWorkerUsage: (events) =>
              emitted.addAll(events.where((e) => e.memberName == 'helper')),
        )..start();
        addTearDown(watcher.dispose);

        final helper = snapshots.single.memberNamed('helper')!;
        expect(helper.fork, 'coordinator');
        expect(helper.parent, 'one-reader');
        expect(emitted, hasLength(1));
        expect(emitted.single.usage.stepIndex, 9);
        expect(emitted.single.usage.model, 'child-model');
        expect(acp.SwarmWatcher.suppressedForkUsageCount, 1);

        final synced = acp.readSwarmSnapshotSync(tmp.path, swarmId)!;
        expect(synced.memberNamed('helper')!.fork, 'coordinator');
      },
    );

    test('SwarmWatcher offloads to Isolate.run when rosterNamesChanged resets a non-empty board', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-roster-iso-');
      addTearDown(() => tmp.delete(recursive: true));
      addTearDown(acp.SwarmWatcher.clearDiskCache);
      const swarmId = 'swarm-roster-iso-coord';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final membersFile = File(p.join(swarmDir.path, 'members.json'));
      final boardFile = File(p.join(swarmDir.path, 'board.jsonl'));

      membersFile.writeAsStringSync(
        jsonEncode({
          'title': 'Roster Offload Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      boardFile.writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': '@late-worker please take over'})}\n',
      );

      final received = <SwarmSnapshot>[];
      Completer<void>? nextSnap;
      final watcher = acp.SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: (snap) {
          received.add(snap);
          final pending = nextSnap;
          if (pending != null && !pending.isCompleted) {
            pending.complete();
          }
        },
      )..start();
      addTearDown(watcher.dispose);

      expect(received, hasLength(1));
      expect(watcher.isolateOffloadCount, 0);
      expect(received.single.messages.single.mentions, isEmpty);

      // Adding a new roster member changes rosterNames -> boardReader.reset()
      // offloads the full board re-read/re-parse to Isolate.run.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      membersFile.writeAsStringSync(
        jsonEncode({
          'title': 'Roster Offload Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
            'late-worker': {
              'conversation_id': 'conv-late-worker',
              'role': 'worker',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      nextSnap = Completer<void>();
      watcher.checkNow();
      expect(watcher.isolateOffloadCount, 1);
      expect(watcher.isSyncInFlight, isTrue);

      await nextSnap.future.timeout(const Duration(seconds: 5));
      expect(watcher.isSyncInFlight, isFalse);
      expect(received, hasLength(2));
      expect(received.last.memberNamed('late-worker'), isNotNull);
      expect(received.last.messages.single.mentions, ['late-worker']);
    });

    test('SwarmWatcher offloads large unread delta (> 256 KiB), coalesces overlapping polls, and drops results on dispose', () async {
      final tmp = await Directory.systemTemp.createTemp('swarm-delta-iso-');
      addTearDown(() => tmp.delete(recursive: true));
      addTearDown(acp.SwarmWatcher.clearDiskCache);
      const swarmId = 'swarm-delta-iso-coord';
      final swarmDir = Directory(
        p.join(tmp.path, swarmId, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      final membersFile = File(p.join(swarmDir.path, 'members.json'));
      final boardFile = File(p.join(swarmDir.path, 'board.jsonl'));

      membersFile.writeAsStringSync(
        jsonEncode({
          'title': 'Large Delta Swarm',
          'members': {
            'coordinator': {
              'conversation_id': swarmId,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      boardFile.writeAsStringSync(
        '${jsonEncode({'seq': 1, 'agent': 'coordinator', 'text': 'init'})}\n',
      );

      final received = <SwarmSnapshot>[];
      final watcher = acp.SwarmWatcher(
        brainDir: tmp.path,
        swarmId: swarmId,
        pollInterval: const Duration(hours: 1),
        onSnapshot: received.add,
      )..start();
      addTearDown(watcher.dispose);

      expect(received, hasLength(1));
      expect(watcher.isolateOffloadCount, 0);

      // Append > 256 KiB to board.jsonl so the single-poll delta exceeds the
      // offload threshold.
      final padding = 'x' * 4096;
      final burst = StringBuffer();
      for (var seq = 2; seq <= 70; seq++) {
        burst.writeln(
          jsonEncode({
            'seq': seq,
            'agent': 'coordinator',
            'text': '$seq:$padding',
          }),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      boardFile.writeAsStringSync('$burst', mode: FileMode.append);
      watcher.checkNow();
      expect(watcher.isolateOffloadCount, 1);
      expect(watcher.isSyncInFlight, isTrue);

      // Trigger an overlapping checkNow() with another appended message while
      // the first isolate is in flight: must coalesce without spawning a second
      // concurrent isolate, then pick up seq 71 once the first isolate returns.
      boardFile.writeAsStringSync(
        '${jsonEncode({'seq': 71, 'agent': 'coordinator', 'text': 'tail-while-inflight'})}\n',
        mode: FileMode.append,
      );
      watcher.checkNow();
      expect(watcher.isolateOffloadCount, 1);

      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while ((received.last.headSeq < 71 || watcher.isSyncInFlight) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(received.last.headSeq, 71);
      expect(received.last.messages, hasLength(71));
      expect(received.last.messages.last.text, 'tail-while-inflight');

      // Dispose while a second large-delta offload is in flight: stale result
      // must be dropped with zero onSnapshot callbacks after dispose.
      final burst2 = StringBuffer();
      for (var seq = 72; seq <= 140; seq++) {
        burst2.writeln(
          jsonEncode({
            'seq': seq,
            'agent': 'coordinator',
            'text': '$seq:$padding',
          }),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      boardFile.writeAsStringSync('$burst2', mode: FileMode.append);
      final countBeforeDispose = received.length;
      watcher.checkNow();
      expect(watcher.isSyncInFlight, isTrue);
      watcher.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(received.length, countBeforeDispose);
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

  // Opt-in real ACP smoke: REAL_AGY_SWARM_TEST=1 flutter test
  // test/swarm/swarm_model_test.dart --plain-name 'Real agy acp'
  //
  // AGY_EXECUTABLE may point straight at agy.exe. AGY_ROOT may point to a
  // BaoCode-managed agy root whose bin/<version>/ contains
  // antigravity[.exe]; when neither is set, the system binary on PATH is
  // used. AGY_SWARM_MODEL selects a currently available model. The test uses
  // a temp workspace and a temp --gemini-dir, so it does not join or change
  // the user's own conversations. It asks for read-only work, default
  // permissions, at most two workers and one helper, and cleans up its own
  // swarm workers afterwards.
  test(
    'Real agy acp /swarm two-round reuse and fork smoke',
    () async {
      final tmp = await Directory.systemTemp.createTemp('agy-real-swarm-');
      addTearDown(() => tmp.delete(recursive: true));
      final ws = Directory(p.join(tmp.path, 'ws'))..createSync();
      File(p.join(ws.path, 'one.txt')).writeAsStringSync('Module One: auth\n');
      File(p.join(ws.path, 'two.txt'))
          .writeAsStringSync('Module Two: billing\n');
      final geminiDir = Directory(p.join(tmp.path, 'gemini'))
        ..createSync(recursive: true);
      final brainDir = p.join(geminiDir.path, 'antigravity-cli', 'brain');

      String executable;
      final override = Platform.environment['AGY_EXECUTABLE'];
      final root = Platform.environment['AGY_ROOT'];
      if (override != null && override.isNotEmpty) {
        executable = override;
        expect(
          File(executable).existsSync(),
          isTrue,
          reason: 'AGY_EXECUTABLE does not exist: $executable',
        );
      } else if (root != null && root.isNotEmpty) {
        final managed = acp.ManagedAgy(root);
        final version = managed.versionSync();
        expect(
          version,
          isNotNull,
          reason: 'AGY_ROOT has no installed antigravity binary: $root',
        );
        executable = managed.executableOf(version!);
      } else {
        // Shortest path read: only locate the binary, never print or read
        // token/credential material; the temp gemini dir stays separate.
        final path =
            Platform.environment['PATH'] ?? Platform.environment['Path'] ?? '';
        final separator = Platform.isWindows ? ';' : ':';
        final names = Platform.isWindows
            ? const ['agy.exe', 'antigravity.exe']
            : const ['agy', 'antigravity'];
        final candidates = [
          for (final folder in path.split(separator))
            if (folder.isNotEmpty)
              for (final name in names) p.join(folder, name),
        ];
        final found = candidates
            .where((file) => File(file).existsSync())
            .firstOrNull;
        expect(
          found,
          isNotNull,
          reason: 'Set AGY_ROOT to a managed install or put agy/antigravity on PATH',
        );
        executable = found!;
      }
      final model =
          Platform.environment['AGY_SWARM_MODEL'] ?? 'gemini-4-neon-low';
      final runtime = _DirectAgyRuntime(executable, geminiDir.path);
      final transport = await AgyTransport.start(
        ClaudeLaunch(
          cwd: ws.path,
          model: model,
          permissionMode: 'default',
          persist: false,
          folderInstructions: false,
        ),
        runtime: runtime,
        // _DirectAgyRuntime has no brain-dir capability. Without this the
        // watcher would see null and never observe the temp native swarm.
        brainDir: brainDir,
      );
      addTearDown(transport.close);

      final swarmUpdates = <SwarmSnapshot>[];
      final swarmTools = <String>[];
      final swarmInputs = <Map<String, Object?>>[];
      final results = <Map<String, Object?>>[];
      final sub = transport.messages.listen((msg) {
        // Default mode: allow only board coordination, deny mutations.
        if (msg case {
          'type': 'control_request',
          'request_id': final String requestId,
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': final String toolName,
          },
        }) {
          final request = (msg['request'] as Map).cast<String, Object?>();
          final input = request['input'] as Map? ?? const {};
          final readPath = switch (input) {
            {'file_path': final String value} => value,
            {'path': final String value} => value,
            _ => null,
          };
          // Reads of the two fixtures are fine; all other file/shell tools
          // stay denied. Board tools are allowed under default permissions.
          final fixtureRead = readPath != null && p.isWithin(ws.path, readPath);
          final allowed =
              toolName == 'Swarm' ||
              toolName == 'SendMessage' ||
              toolName == 'SwarmBoard' ||
              fixtureRead;
          transport.write({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': requestId,
              'response': {
                'behavior': allowed ? 'allow' : 'deny',
                'message': allowed
                    ? ''
                    : 'Smoke test allows only swarm board tools',
              },
            },
          });
        }
        if (msg case {
          'type': 'system',
          'subtype': 'swarm_update',
          'swarm': final Map raw,
        }) {
          swarmUpdates.add(SwarmSnapshot.fromJson(raw.cast<String, Object?>()));
        }
        if (msg case {
          'type': 'assistant',
          'message': {'content': final List blocks},
        }) {
          for (final b in blocks) {
            if (b case {
              'type': 'tool_use',
              'name': final String name,
              'input': final Map input,
            }) {
              if (name == 'Swarm' ||
                  name == 'SendMessage' ||
                  name == 'SwarmBoard') {
                swarmTools.add(name);
                if (name == 'Swarm') {
                  swarmInputs.add(input.cast<String, Object?>());
                }
              }
            }
          }
        }
        if (msg['type'] == 'result') results.add(msg);
      });
      addTearDown(sub.cancel);

      transport.write({
        'type': 'control_request',
        'request_id': 'init-1',
        'request': {'subtype': 'initialize'},
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));

      Future<void> turn(String text, String uuid) async {
        final before = results.length;
        transport.write({
          'type': 'user',
          'uuid': uuid,
          'message': {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': text},
            ],
          },
        });
        while (results.length == before) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      await turn(
        '/swarm Read only one.txt and two.txt with exactly two workers '
            '(one-reader and two-reader). Each must read its own file and post a '
            'one-sentence summary to the board. In a second round, reuse a '
            'waiting one-reader by @name to verify the other summary. In that '
            'second round, explicitly tell one-reader to create exactly one '
            'helper named context-checker using swarm add with fork:coordinator. '
            'That helper must confirm the goal from the forked context and post '
            '[done] back to one-reader; one-reader must then post its own second '
            '[done] to the coordinator. Do not create narrator or monitor '
            'workers for this bounded smoke. Do not edit files or change '
            'permissions. Wait for all three worker reports before summarizing. '
            'Keep the workers waiting for a separate cleanup turn.',
        'u-1',
      );
      expect(
        results.last['is_error'],
        isNot(true),
        reason: '${results.last['result']}',
      );
      expect(swarmTools, contains('Swarm'));
      expect(swarmUpdates, isNotEmpty);
      final first = swarmUpdates.last;
      expect(first.members.length, greaterThanOrEqualTo(3));
      expect(first.messages.length, greaterThanOrEqualTo(3));
      final workers = first.members
          .where((m) => m.role == acp.SwarmMemberRole.worker)
          .toList();
      expect(workers.length, greaterThanOrEqualTo(2));
      expect(
        workers.map((m) => m.conversationId).toSet().length,
        greaterThanOrEqualTo(2),
        reason: 'Two workers must be independent native conversations',
      );

      // Cleanup is bounded to swarm members this test started: the native
      // coordinator owns the kills, and the temp conversation ends with it.
      await turn(
        'Finish the swarm now: @coordinator post [done] and kill only the '
            'workers and helpers this swarm added. Do not edit files or touch '
            'anything outside this swarm.',
        'u-2',
      );
      expect(
        results.last['is_error'],
        isNot(true),
        reason: '${results.last['result']}',
      );
      final last = swarmUpdates.last;
      expect(last.messages, isNotEmpty);

      // Self-contained evidence, written before assertions so a failed native
      // fork attempt can be diagnosed without the temp fixture being deleted.
      // Only data from this isolated swarm is included: no user files and no
      // credential material.
      final workerSwarmCalls = <Map<String, Object?>>[];
      for (final member in last.members) {
        final transcript = File(
          p.join(
            brainDir,
            member.conversationId,
            '.system_generated',
            'logs',
            'transcript.jsonl',
          ),
        );
        if (!transcript.existsSync()) continue;
        void collect(Object? value) {
          if (value is Map) {
            if (value['name'] == 'swarm' && value['args'] is Map) {
              final args = <String, Object?>{};
              for (final entry in (value['args'] as Map).entries) {
                Object? argument = entry.value;
                if (argument is String) {
                  try {
                    argument = jsonDecode(argument);
                  } on FormatException {
                    /* Plain string. */
                  }
                }
                args['${entry.key}'] = argument;
              }
              workerSwarmCalls.add({'calledBy': member.name, ...args});
            }
            for (final entry in value.values) {
              collect(entry);
            }
          } else if (value is List) {
            for (final entry in value) {
              collect(entry);
            }
          }
        }

        for (final line in transcript.readAsLinesSync()) {
          try {
            collect(jsonDecode(line));
          } on FormatException {
            /* Incomplete tail. */
          }
        }
      }
      final evidenceFile = Platform.environment['AGY_SWARM_REPORT'];
      if (evidenceFile != null && evidenceFile.isNotEmpty) {
        final stepsByMember = <String, List<Map<String, Object?>>>{};
        for (final member in last.members) {
          stepsByMember[member.name] = [
            for (final step in member.steps) step.toJson(),
          ];
        }
        final rawRoster = <String, Map<String, Object?>>{};
        for (final member in last.members) {
          rawRoster[member.name] = {
            'conversationId': member.conversationId,
            'role': member.role.name,
            'model': member.model,
            'appliedModel': member.appliedModel,
            'desiredModel': member.desiredModel,
            'parent': member.parent,
            'fork': member.fork,
            'mode': member.mode,
            'effort': member.effort,
            'derivedParent': last.parentOf(member)?.name,
            'derivedDepth': last.memberDepth(member),
          };
        }
        final workerSwarmEvidenceLines = <String, List<String>>{};
        for (final member in last.members) {
          if (member.conversationId.isEmpty) continue;
          final transcript = File(
            p.join(
              brainDir,
              member.conversationId,
              '.system_generated',
              'logs',
              'transcript.jsonl',
            ),
          );
          if (!transcript.existsSync()) continue;
          try {
            final lines = transcript
                .readAsLinesSync()
                .where(
                  (line) =>
                      line.toLowerCase().contains('swarm') ||
                      line.toLowerCase().contains('fork'),
                )
                .toList();
            if (lines.isNotEmpty) {
              workerSwarmEvidenceLines[member.name] = lines;
            }
          } on Object {
            // Evidence is best-effort; assertions below still report failure.
          }
        }

        Object? rawRosterFromDisk;
        final rawMembersFile = File(
          p.join(
            brainDir,
            last.swarmId,
            '.system_generated',
            'swarm',
            'members.json',
          ),
        );
        if (rawMembersFile.existsSync()) {
          try {
            rawRosterFromDisk = jsonDecode(rawMembersFile.readAsStringSync());
          } on Object {
            rawRosterFromDisk = '<unparseable>';
          }
        }
        final report = {
          'rawRosterFromDisk': rawRosterFromDisk,
          'workerSwarmCalls': workerSwarmCalls,
          'rootSwarmToolCalls': [
            for (final input in swarmInputs)
              {
                'action': input['action'],
                'name': input['name'],
                'fork': input['fork'],
                'channels': input['channels'],
                'model': input['model'],
                'mode': input['mode'],
              },
          ],
          'roster': rawRoster,
          'board': [
            for (final message in last.messages)
              {
                'seq': message.seq,
                'agent': message.agent,
                'kind': message.kind,
                'isDone': message.isDone,
                'mentions': message.mentions,
                'text': message.text,
              },
          ],
          'workerSteps': stepsByMember,
          'workerSwarmEvidenceLines': workerSwarmEvidenceLines,
          'snapshotCount': swarmUpdates.length,
          'finalHeadSeq': last.headSeq,
        };
        File(evidenceFile).writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(report)}\n',
        );
      }

      final conversationByName = <String, String>{
        for (final m in last.members) m.name: m.conversationId,
      };
      final workerNames = workers.map((m) => m.name).toSet();
      final doneByWorker = <String, List<SwarmMessage>>{};
      for (final message in last.messages) {
        if (!message.isDone || !workerNames.contains(message.agent)) continue;
        doneByWorker.putIfAbsent(message.agent, () => []).add(message);
      }
      final reused = doneByWorker.entries.where((e) => e.value.length >= 2);
      expect(
        reused,
        isNotEmpty,
        reason:
            'Second round must produce a second [done] from the same worker '
            'conversation',
      );
      final reuse = reused.first;
      final firstDoneSeq = reuse.value
          .map((m) => m.seq)
          .reduce((a, b) => a < b ? a : b);
      final rebriefed = last.messages.any(
        (message) =>
            message.seq > firstDoneSeq &&
            message.agent == 'coordinator' &&
            message.mentions.contains(reuse.key),
      );
      expect(
        rebriefed,
        isTrue,
        reason: 'Second round must reuse the waiting worker by @name',
      );
      expect(
        conversationByName[reuse.key],
        workers.firstWhere((m) => m.name == reuse.key).conversationId,
        reason: 'Round reuse must stay in the same native conversation',
      );

      final forkCalls = [
        ...swarmInputs,
        ...workerSwarmCalls,
      ].where((input) => input['action'] == 'add' && input['fork'] != null);
      expect(
        forkCalls.any((input) => input['fork'] == 'coordinator'),
        isTrue,
        reason: 'The explicit helper request must use native fork',
      );
      expect(last.memberNamed('context-checker'), isNotNull);
      expect(
        last.messages.any(
          (message) => message.agent == 'context-checker' && message.isDone,
        ),
        isTrue,
      );
      // Only fields and counters observed in this isolated native swarm.
      // ignore: avoid_print
      print(
        'NATIVE_SWARM_EVIDENCE ${jsonEncode({
          'distinctWorkerConversations': workers.map((m) => m.conversationId).toSet().length,
          'reusedWorker': reuse.key,
          'completedRounds': reuse.value.length,
          'forkCalls': forkCalls.length,
          'helperParent': last.memberNamed('context-checker')?.parent,
          'workerModels': {for (final m in workers) m.name: m.model},
          'boardPosts': last.messages.length,
          'observedCacheReadTokens': last.members.fold<int>(0, (sum, member) => sum + member.steps.fold<int>(0, (sum, step) => sum + step.cacheReadTokens)),
        })}',
      );
    },
    skip: Platform.environment['REAL_AGY_SWARM_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

/// Minimal real-process runtime for the opt-in smoke: no credential probing,
/// no model/version CLI calls, and no access to user conversation folders.
class _DirectAgyRuntime implements AgyRuntime {
  _DirectAgyRuntime(this.executable, this.geminiDir);

  final String executable;
  final String geminiDir;

  @override
  Future<String?> version() async => 'smoke';

  @override
  Future<String> latestVersion() async => 'smoke';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<AcpTransport> start(String cwd) async {
    final environment = {
      ...Platform.environment,
      'AGY_CLI_DISABLE_AUTO_UPDATE': 'true',
    };
    final process = await Process.start(
      executable,
      ['acp', '--disable-telemetry', '--gemini-dir', geminiDir],
      workingDirectory: cwd,
      environment: environment,
      includeParentEnvironment: false,
    );
    return AcpProcessTransport(process);
  }

  @override
  void warm() {}

  @override
  Future<List<acp.AgyModel>> models({bool refresh = false}) async => const [];

  @override
  List<acp.AgyModel>? get cachedModels => null;

  @override
  String? get signedInAccount => null;

  @override
  acp.AgyQuota? get cachedQuota => null;

  @override
  Future<acp.AgyQuota> quota({bool refresh = false}) async =>
      acp.AgyQuota(groups: const [], fetchedAt: DateTime.now());

  @override
  Future<void> signIn({Future<void>? cancel}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  Future<void> stopAll() async {}
}
