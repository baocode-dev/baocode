import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeAgent implements AcpTransport {
  _FakeAgent(this.onRequest);

  final Future<Object?> Function(_FakeAgent agent, String method, Map params)
  onRequest;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exit = Completer<AcpExit>();
  final List<(String, Map)> requests = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<AcpExit> get exited => _exit.future;

  @override
  void write(Map<String, Object?> message) {
    if (message['method'] case final String method) {
      final params = message['params'] as Map? ?? const {};
      requests.add((method, params));
      final id = message['id'];
      if (id == null) {
        unawaited(onRequest(this, method, params));
        return;
      }
      unawaited(
        onRequest(this, method, params).then(
          (result) => _send({'jsonrpc': '2.0', 'id': id, 'result': result}),
          onError: (Object error) => _send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32603, 'message': '$error'},
          }),
        ),
      );
    }
  }

  void _send(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  void say(String session, Map<String, Object?> update) => _send({
    'jsonrpc': '2.0',
    'method': 'session/update',
    'params': {'sessionId': session, 'update': update},
  });

  @override
  void close() {
    if (_exit.isCompleted) return;
    _exit.complete(const AcpExit(0));
    unawaited(_out.close());
  }
}

class _FakeRuntime implements AgyRuntime {
  _FakeRuntime(this.agent);

  final _FakeAgent Function() agent;
  final List<_FakeAgent> started = [];

  @override
  Future<String?> version() async => '1.5.14';

  @override
  Future<AcpTransport> start(String cwd) async {
    final made = agent();
    started.add(made);
    return made;
  }

  @override
  Future<void> deleteSession(String sessionId) async {}

  @override
  void warm() {}

  @override
  Future<String> latestVersion() async => '1.5.14';

  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}

  @override
  Future<List<AgyModel>> models({bool refresh = false}) async => const [];

  @override
  List<AgyModel>? get cachedModels => null;

  @override
  String? get signedInAccount => null;

  @override
  AgyQuota? get cachedQuota => null;

  @override
  Future<AgyQuota> quota({bool refresh = false}) async =>
      AgyQuota(groups: const [], fetchedAt: DateTime.now());

  @override
  Future<void> signIn({Future<void>? cancel}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<void> stopAll() async {}
}

class _Harness {
  _Harness(this.core) {
    core.messages.listen((m) {
      if (m['type'] == 'result') {
        results.add(m);
        _done?.complete();
        _done = null;
      }
    });
  }

  final AgyTransportCore core;
  final List<Map<String, Object?>> results = [];
  Completer<void>? _done;
  var _seq = 0;

  Future<void> send(String text) {
    _done = Completer<void>();
    core.write({
      'type': 'user',
      'uuid': 'u-${++_seq}',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });
    return _done!.future;
  }
}

Future<Object?> Function(_FakeAgent, String, Map) _agentPrompting(
  Future<Object?> Function(_FakeAgent agent, String session) prompt, {
  String sessionId = 'agy-wd-session',
}) => (agent, method, params) async {
  switch (method) {
    case 'initialize':
      return {'protocolVersion': 1};
    case 'session/new':
      return {'sessionId': sessionId};
    case 'session/prompt':
      return prompt(agent, params['sessionId'] as String);
    default:
      return {};
  }
};

void main() {
  late Directory tempDir;
  late String cwd;
  late String configDir;
  late String brainDir;
  late Duration origSubagentPollInterval;
  late Duration origBgTaskPollInterval;

  setUp(() {
    SwarmWatcher.clearDiskCache();
    tempDir = Directory.systemTemp.createTempSync('agy-watchdog-test-');
    cwd = p.join(tempDir.path, 'work');
    configDir = p.join(tempDir.path, 'config');
    brainDir = p.join(tempDir.path, 'brain');
    Directory(cwd).createSync(recursive: true);
    Directory(configDir).createSync(recursive: true);
    Directory(brainDir).createSync(recursive: true);

    origSubagentPollInterval = AgyTransportCore.subagentPollInterval;
    origBgTaskPollInterval = AgyTransportCore.bgTaskPollInterval;
    AgyTransportCore.stallAfter = const Duration(milliseconds: 200);
    AgyTransportCore.backgroundStallAfter = const Duration(milliseconds: 600);
    AgyTransportCore.checkEvery = const Duration(milliseconds: 20);
    AgyTransportCore.cancelGrace = const Duration(milliseconds: 100);
    AgyTransportCore.subagentPollInterval = const Duration(milliseconds: 25);
    AgyTransportCore.bgTaskPollInterval = const Duration(milliseconds: 25);
  });

  tearDown(() {
    SwarmWatcher.clearDiskCache();
    AgyTransportCore.stallAfter = const Duration(minutes: 15);
    AgyTransportCore.backgroundStallAfter = const Duration(minutes: 45);
    AgyTransportCore.checkEvery = const Duration(minutes: 1);
    AgyTransportCore.cancelGrace = const Duration(seconds: 15);
    AgyTransportCore.subagentPollInterval = origSubagentPollInterval;
    AgyTransportCore.bgTaskPollInterval = origBgTaskPollInterval;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<AgyTransportCore> startCore(_FakeRuntime runtime) =>
      AgyTransportCore.start(
        AgyLaunchOptions(
          cwd: cwd,
          model: 'gemini-3.8-flash',
          baseEnvironment: {'CLAUDE_CONFIG_DIR': configDir},
          brainDir: brainDir,
        ),
        runtime: runtime,
        brainDir: brainDir,
      );

  test('saying nothing with no background work triggers stallAfter', () async {
    final runtime = _FakeRuntime(
      () => _FakeAgent(_agentPrompting((_, _) => Completer<Object?>().future)),
    );
    final core = await startCore(runtime);
    addTearDown(core.close);
    final harness = _Harness(core);

    await harness.send('hello');
    expect(harness.results.single['is_error'], true);
    expect(harness.results.single['result'], contains('stopped answering'));
    expect(runtime.started.single.exited, completes);
  });

  test('active background subagent silent within backgroundStallAfter is waited for', () async {
    const subConv = '11111111-1111-1111-1111-111111111111';
    final subLog = File(
      p.join(
        brainDir,
        subConv,
        '.system_generated',
        'logs',
        'transcript.jsonl',
      ),
    )..createSync(recursive: true);
    subLog.writeAsStringSync(
      '${jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'status': 'RUNNING',
        'tool_calls': [
          {'name': 'read_file'},
        ],
      })}\n',
    );

    final runtime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          agent.say(session, {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'sub1',
            'name': 'invoke_subagent',
            'kind': 'other',
            'status': 'in_progress',
            'rawInput': {'Role': 'Researcher', 'Prompt': 'Long synthesis'},
          });
          agent.say(session, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': 'sub1',
            'status': 'completed',
            'content': [
              {
                'type': 'content',
                'content': {
                  'type': 'text',
                  'text': 'Started subagent conversationId: $subConv',
                },
              },
            ],
          });
          await Future<void>.delayed(const Duration(milliseconds: 360));
          subLog.writeAsStringSync(
            '${jsonEncode({'step_index': 2, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'tool_calls': const <Object?>[], 'content': 'Done'})}\n',
            mode: FileMode.append,
          );
          return {'stopReason': 'end_turn'};
        }),
      ),
    );
    final core = await startCore(runtime);
    addTearDown(core.close);
    final harness = _Harness(core);

    await harness.send('delegate research');
    expect(harness.results.single['subtype'], 'success');
    expect(harness.results.single['is_error'], false);
  });

  test('active background subagent writing transcript refreshes deadline beyond backgroundStallAfter', () async {
    const subConv = '22222222-2222-2222-2222-222222222222';
    final subLog = File(
      p.join(
        brainDir,
        subConv,
        '.system_generated',
        'logs',
        'transcript.jsonl',
      ),
    )..createSync(recursive: true);
    subLog.writeAsStringSync(
      '${jsonEncode({
        'step_index': 1,
        'type': 'PLANNER_RESPONSE',
        'status': 'RUNNING',
        'tool_calls': [
          {'name': 'read_file'},
        ],
      })}\n',
    );

    final runtime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          agent.say(session, {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'sub2',
            'name': 'invoke_subagent',
            'kind': 'other',
            'status': 'in_progress',
            'rawInput': {'Role': 'Coder', 'Prompt': 'Work steadily'},
          });
          agent.say(session, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': 'sub2',
            'status': 'completed',
            'content': [
              {
                'type': 'content',
                'content': {
                  'type': 'text',
                  'text': 'Started subagent conversationId: $subConv',
                },
              },
            ],
          });
          for (var step = 2; step <= 8; step++) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
            subLog.writeAsStringSync(
              '${jsonEncode({
                'step_index': step,
                'type': 'PLANNER_RESPONSE',
                'status': 'RUNNING',
                'tool_calls': [
                  {'name': 'read_file'},
                ],
              })}\n',
              mode: FileMode.append,
            );
          }
          subLog.writeAsStringSync(
            '${jsonEncode({'step_index': 9, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'tool_calls': const <Object?>[], 'content': 'All done'})}\n',
            mode: FileMode.append,
          );
          return {'stopReason': 'end_turn'};
        }),
      ),
    );
    final core = await startCore(runtime);
    addTearDown(core.close);
    final harness = _Harness(core);

    await harness.send('run subagent');
    expect(harness.results.single['subtype'], 'success');
    expect(harness.results.single['is_error'], false);
  });

  test(
    'hung background subagent still times out after backgroundStallAfter',
    () async {
      const subConv = '33333333-3333-3333-3333-333333333333';
      final subLog = File(
        p.join(
          brainDir,
          subConv,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      )..createSync(recursive: true);
      subLog.writeAsStringSync(
        '${jsonEncode({
          'step_index': 1,
          'type': 'PLANNER_RESPONSE',
          'status': 'RUNNING',
          'tool_calls': [
            {'name': 'read_file'},
          ],
        })}\n',
      );

      final runtime = _FakeRuntime(
        () => _FakeAgent(
          _agentPrompting((agent, session) async {
            agent.say(session, {
              'sessionUpdate': 'tool_call',
              'toolCallId': 'sub3',
              'name': 'invoke_subagent',
              'kind': 'other',
              'status': 'in_progress',
              'rawInput': {'Role': 'Hung', 'Prompt': 'Never finishes'},
            });
            agent.say(session, {
              'sessionUpdate': 'tool_call_update',
              'toolCallId': 'sub3',
              'status': 'completed',
              'content': [
                {
                  'type': 'content',
                  'content': {
                    'type': 'text',
                    'text': 'Started subagent conversationId: $subConv',
                  },
                },
              ],
            });
            return Completer<Object?>().future;
          }),
        ),
      );
      final core = await startCore(runtime);
      addTearDown(core.close);
      final harness = _Harness(core);

      final startedAt = DateTime.now();
      await harness.send('launch hung subagent');
      final elapsed = DateTime.now().difference(startedAt);
      expect(elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 500)));
      expect(harness.results.single['is_error'], true);
      expect(harness.results.single['result'], contains('stopped answering'));
      expect(runtime.started.single.exited, completes);
    },
  );

  test('non-daemon background command is waited for across turns', () async {
    var promptCount = 0;
    final runtime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          promptCount++;
          if (promptCount == 1) {
            agent.say(session, {
              'sessionUpdate': 'tool_call',
              'toolCallId': 'bg-cmd-1',
              'name': 'run_command',
              'kind': 'execute',
              'status': 'in_progress',
              'rawInput': {'CommandLine': 'cargo build'},
            });
            agent.say(session, {
              'sessionUpdate': 'tool_call_update',
              'toolCallId': 'bg-cmd-1',
              'status': 'in_progress',
              'content': [
                {
                  'type': 'content',
                  'content': {
                    'type': 'text',
                    'text':
                        'Tool is running as a background task with task id: $session/task-1',
                  },
                },
              ],
            });
            await Future<void>.delayed(const Duration(milliseconds: 80));
            return {'stopReason': 'end_turn'};
          }
          await Future<void>.delayed(const Duration(milliseconds: 350));
          return {'stopReason': 'end_turn'};
        }),
      ),
    );
    final core = await startCore(runtime);
    addTearDown(core.close);
    final taskStarted = <Map<String, Object?>>[];
    core.messages.listen((m) {
      if (m['type'] == 'system' && m['subtype'] == 'task_started') {
        taskStarted.add(m);
      }
    });
    final harness = _Harness(core);

    await harness.send('start build');
    expect(taskStarted, hasLength(1));
    await harness.send('wait for build');
    expect(harness.results, hasLength(2));
    expect(harness.results[1]['subtype'], 'success');
    expect(harness.results[1]['is_error'], false);
  });

  test('daemon background command does not suppress stall detection', () async {
    final runtime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          agent.say(session, {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'daemon-cmd-1',
            'name': 'run_command',
            'kind': 'execute',
            'status': 'in_progress',
            'rawInput': {'CommandLine': 'npm run dev', 'IsDaemon': true},
          });
          agent.say(session, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': 'daemon-cmd-1',
            'status': 'in_progress',
            'content': [
              {
                'type': 'content',
                'content': {
                  'type': 'text',
                  'text':
                      'Tool is running as a background task with task id: $session/task-1',
                },
              },
            ],
          });
          return Completer<Object?>().future;
        }),
      ),
    );
    final core = await startCore(runtime);
    addTearDown(core.close);
    final taskStarted = <Map<String, Object?>>[];
    core.messages.listen((m) {
      if (m['type'] == 'system' && m['subtype'] == 'task_started') {
        taskStarted.add(m);
      }
    });
    final harness = _Harness(core);

    await harness.send('start dev server');
    expect(taskStarted, hasLength(1));
    expect(harness.results.single['is_error'], true);
    expect(harness.results.single['result'], contains('stopped answering'));
    expect(runtime.started.single.exited, completes);
  });

  test('active swarm workers extend stall timeout, refresh on progress, and time out if truly hung', () async {
    const workerConv = 'swarm-worker-conv-1';

    void writeSwarmFiles(String session, {required int boardSeq}) {
      final swarmDir = Directory(
        p.join(brainDir, session, '.system_generated', 'swarm'),
      )..createSync(recursive: true);
      File(p.join(swarmDir.path, 'members.json')).writeAsStringSync(
        jsonEncode({
          'title': 'Watchdog Swarm',
          'members': {
            'coordinator': {
              'conversation_id': session,
              'role': 'coordinator',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
            'worker-1': {
              'conversation_id': workerConv,
              'role': 'worker',
              'phase': 'RUNNING',
              'wake_mode': 'working',
              'killed': false,
            },
          },
        }),
      );
      final boardLines = [
        for (var i = 1; i <= boardSeq; i++)
          jsonEncode({
            'seq': i,
            'agent': i == 1 ? 'coordinator' : 'worker-1',
            'kind': i == 1 ? 'brief' : 'post',
            'text': 'progress $i',
          }),
      ];
      File(p.join(swarmDir.path, 'board.jsonl'))
          .writeAsStringSync('${boardLines.join('\n')}\n');
      final workerLog = File(
        p.join(
          brainDir,
          workerConv,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      )..createSync(recursive: true);
      workerLog.writeAsStringSync(
        '${jsonEncode({
          'step_index': boardSeq,
          'type': 'PLANNER_RESPONSE',
          'status': 'RUNNING',
          'tool_calls': [
            {'name': 'read_file'},
          ],
        })}\n',
      );
    }

    // Case 1: active worker updates board periodically past
    // backgroundStallAfter -> stays alive and succeeds.
    final activeRuntime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          writeSwarmFiles(session, boardSeq: 1);
          agent.say(session, {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'swarm-add-1',
            'name': 'swarm',
            'kind': 'other',
            'status': 'in_progress',
            'rawInput': {'action': 'add', 'name': 'worker-1'},
          });
          agent.say(session, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': 'swarm-add-1',
            'status': 'completed',
          });
          for (var seq = 2; seq <= 6; seq++) {
            await Future<void>.delayed(const Duration(milliseconds: 160));
            writeSwarmFiles(session, boardSeq: seq);
          }
          return {'stopReason': 'end_turn'};
        }, sessionId: 'agy-swarm-active'),
      ),
    );
    final activeCore = await startCore(activeRuntime);
    addTearDown(activeCore.close);
    final activeHarness = _Harness(activeCore);
    await activeHarness.send('/swarm run');
    expect(activeHarness.results.single['subtype'], 'success');
    expect(activeHarness.results.single['is_error'], false);

    // Case 2: active worker goes completely silent past
    // backgroundStallAfter -> watchdog still fires.
    SwarmWatcher.clearDiskCache();
    final hungRuntime = _FakeRuntime(
      () => _FakeAgent(
        _agentPrompting((agent, session) async {
          writeSwarmFiles(session, boardSeq: 1);
          agent.say(session, {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'swarm-add-2',
            'name': 'swarm',
            'kind': 'other',
            'status': 'in_progress',
            'rawInput': {'action': 'add', 'name': 'worker-1'},
          });
          agent.say(session, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': 'swarm-add-2',
            'status': 'completed',
          });
          return Completer<Object?>().future;
        }, sessionId: 'agy-swarm-hung'),
      ),
    );
    final hungCore = await startCore(hungRuntime);
    addTearDown(hungCore.close);
    final hungHarness = _Harness(hungCore);
    await hungHarness.send('/swarm hung');
    expect(hungHarness.results.single['is_error'], true);
    expect(hungHarness.results.single['result'], contains('stopped answering'));
    expect(hungRuntime.started.single.exited, completes);
  });
}
