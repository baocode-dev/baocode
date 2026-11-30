import 'dart:async';
import 'dart:io';

import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/antigravity/agy_transport_io.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAgent implements AcpTransport {
  _FakeAgent(this.onRequest);

  final Future<Object?> Function(_FakeAgent agent, String method, Map params)
  onRequest;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final _exit = Completer<AcpExit>();
  final List<(String, Map)> requests = [];
  final Map<int, Completer<Object?>> _asked = {};
  int _next = 1000;
  bool closed = false;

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
      return;
    }
    if (message['id'] case final int id) {
      _asked.remove(id)?.complete(message['result']);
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

  Future<Object?> ask(String method, Map<String, Object?> params) {
    final id = ++_next;
    final done = _asked[id] = Completer();
    _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return done.future;
  }

  @override
  void close() {
    closed = true;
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
  Future<String?> version() async => '1.5.19';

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
  Future<String> latestVersion() async => '1.5.19';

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

Future<void> _runTurn(ClaudeCodeTransport transport, String text) async {
  final done = Completer<void>();
  final sub = transport.messages.listen((msg) {
    if (msg['type'] == 'result' && !done.isCompleted) {
      done.complete();
    }
  });
  transport.write({
    'type': 'user',
    'uuid': 'u-${DateTime.now().microsecondsSinceEpoch}',
    'message': {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });
  await done.future.timeout(const Duration(seconds: 10));
  await sub.cancel();
}

void main() {
  late Directory root;
  late Directory project;
  late Directory configDir;
  late Duration previousBotIdleFor;
  late int previousMaxLiveProcesses;

  setUp(() {
    root = Directory.systemTemp.createTempSync('baocode-agy-bot-');
    project = Directory('${root.path}/bot-cwd')..createSync();
    configDir = Directory('${root.path}/claude-cfg')..createSync();
    ClaudeEnvironment.use({
      'HOME': root.path,
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      'CLAUDE_CONFIG_DIR': configDir.path,
    });
    previousBotIdleFor = AgyTransport.botIdleFor;
    previousMaxLiveProcesses = AgyTransport.maxLiveProcesses;
  });

  tearDown(() {
    AgyTransport.botIdleFor = previousBotIdleFor;
    AgyTransport.maxLiveProcesses = previousMaxLiveProcesses;
    ClaudeEnvironment.use(null);
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('bot workspace offers Antigravity ACP models and launches with '
      'ownPrompt and approvesAll', () async {
    ClaudeLaunch? launched;
    final providers = ModelProviders.memory(
      providers: const [
        ModelProvider(
          id: 'agy',
          name: 'Antigravity',
          protocol: ProviderProtocol.agy,
          models: [ProviderModel(id: 'gemini-3.8-flash')],
        ),
      ],
    );
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(
        cwd: project.path,
        settings: {
          'mode': 'agent',
          'permission': 'bypassPermissions',
          'model': modelRef('agy', 'gemini-3.8-flash'),
        },
        workspace: () => const KernelWorkspace(
          folders: [],
          instructions: 'You are Xiaobao, a friendly chat bot.',
          ownPrompt: true,
          tools: ['WebSearch', 'WebFetch', 'Read'],
          approvesAll: true,
        ),
      ),
      start: (launch) async {
        launched = launch;
        return MockClaudeCodeTransport();
      },
      providers: providers,
    );
    addTearDown(kernel.dispose);

    expect(
      kernel.model.options.any(
        (o) => o.id == modelRef('agy', 'gemini-3.8-flash'),
      ),
      isTrue,
    );
    expect(kernel.model.selected, modelRef('agy', 'gemini-3.8-flash'));

    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await pumpEventQueue();

    expect(launched, isNotNull);
    expect(launched!.agy, isTrue);
    expect(launched!.ownPrompt, isTrue);
    expect(launched!.approvesAll, isTrue);
    expect(launched!.instructions, 'You are Xiaobao, a friendly chat bot.');
  });

  test('ownPrompt keeps systemPrompt.append with bot instructions and omits '
      'coding prompt and project CLAUDE.md', () async {
    File('${project.path}/CLAUDE.md')
        .writeAsStringSync('SECRET PROJECT CODING RULE');
    Map<String, Object?>? newSessionParams;
    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            newSessionParams = params.cast<String, Object?>();
            return {'sessionId': 'agy-bot-prompt'};
          case 'session/set_config_option':
            return {};
          case 'session/prompt':
            agent.say(params['sessionId'] as String, {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'hello!'},
            });
            return {'stopReason': 'end_turn'};
        }
        return {};
      }),
    );

    final transport = await AgyTransport.start(
      ClaudeLaunch(
        cwd: project.path,
        agy: true,
        model: 'gemini-3.8-flash',
        instructions: 'You are Xiaobao, speak casually.',
        ownPrompt: true,
        approvesAll: true,
      ),
      runtime: runtime,
    );
    addTearDown(transport.close);

    await _runTurn(transport, 'hi');

    final append =
        (((newSessionParams?['_meta'] as Map?)?['antigravity']
                    as Map?)?['systemPrompt']
                as Map?)?['append']
            as String?;
    expect(append, isNotNull);
    expect(append, contains('You are Xiaobao, speak casually.'));
    expect(append, contains('<system-reminder>'));
    expect(append, isNot(contains('<citing_code>')));
    expect(append, isNot(contains('<file_links>')));
    expect(append, isNot(contains('SECRET PROJECT CODING RULE')));
  });

  test(
    'approvesAll auto-approves tools and auto-answers elicitation forms, '
    'free-text forms, and interaction_ prompts without asking the kernel',
    () async {
      Object? toolPermReply;
      Object? choiceElicitReply;
      Object? freeTextElicitReply;
      Object? interactionReply;
      final kernelAsked = <Map<String, Object?>>[];

      final runtime = _FakeRuntime(
        () => _FakeAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-bot-auto'};
            case 'session/set_config_option':
              return {};
            case 'session/prompt':
              final session = params['sessionId'] as String;
              // 1. Tool permission request (even in default mode).
              toolPermReply = await agent.ask('session/request_permission', {
                'sessionId': session,
                'toolCall': {
                  'toolCallId': 'call-bash-1',
                  'title': 'run_command',
                  'kind': 'execute',
                  'rawInput': {'CommandLine': 'echo hi'},
                },
                'options': [
                  {'kind': 'allow_once', 'optionId': 'allow-1'},
                  {'kind': 'reject_once', 'optionId': 'reject-1'},
                ],
              });
              // 2. Choice elicitation form (single + multi select).
              choiceElicitReply = await agent.ask('elicitation/create', {
                'sessionId': session,
                'requestedSchema': {
                  'type': 'object',
                  'properties': {
                    'q1': {
                      'type': 'string',
                      'title': 'Which style?',
                      'oneOf': [
                        {'const': '1', 'title': 'Short'},
                        {'const': '2', 'title': 'Detailed'},
                      ],
                    },
                    'q1_other': {'type': 'string'},
                    'q2': {
                      'type': 'array',
                      'title': 'Topics?',
                      'items': {
                        'anyOf': [
                          {'const': 'a', 'title': 'News'},
                          {'const': 'b', 'title': 'Tech'},
                        ],
                      },
                    },
                  },
                },
              });
              // 3. Free-text elicitation form (not matching AgyQuestionForm).
              freeTextElicitReply = await agent.ask('elicitation/create', {
                'sessionId': session,
                'requestedSchema': {
                  'type': 'object',
                  'properties': {
                    'note': {'type': 'string', 'title': 'Any preference?'},
                    'confirm': {'type': 'boolean', 'title': 'Continue?'},
                  },
                },
              });
              // 4. Subagent interaction_* permission prompt.
              interactionReply = await agent.ask('session/request_permission', {
                'sessionId': session,
                'toolCall': {
                  'toolCallId': 'interaction_sub_1',
                  'title': 'Pick an approach',
                },
                'options': [
                  {'optionId': 'opt-first', 'name': 'Option A'},
                  {'optionId': 'opt-second', 'name': 'Option B'},
                ],
              });
              agent.say(session, {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': 'all done'},
              });
              return {'stopReason': 'end_turn'};
          }
          return {};
        }),
      );

      final transport = await AgyTransport.start(
        ClaudeLaunch(
          cwd: project.path,
          agy: true,
          model: 'gemini-3.8-flash',
          permissionMode: 'default',
          approvesAll: true,
        ),
        runtime: runtime,
      );
      addTearDown(transport.close);

      final sub = transport.messages.listen((msg) {
        if (msg['type'] == 'control_request') {
          kernelAsked.add(msg);
        }
      });
      addTearDown(sub.cancel);

      await _runTurn(transport, 'go');

      expect(kernelAsked, isEmpty);
      expect(toolPermReply, {
        'outcome': {'outcome': 'selected', 'optionId': 'allow-1'},
      });
      expect(choiceElicitReply, {
        'action': 'accept',
        'content': {
          'q1': '1',
          'q2': ['a'],
        },
      });
      expect(freeTextElicitReply, {
        'action': 'accept',
        'content': {'note': '你来决定', 'confirm': true},
      });
      expect(interactionReply, {
        'outcome': {'outcome': 'selected', 'optionId': 'opt-first'},
      });
    },
  );

  test('bot sessions use shorter botIdleFor and LRU-evict idle processes at '
      'maxLiveProcesses', () async {
    AgyTransport.botIdleFor = const Duration(milliseconds: 80);
    AgyTransport.maxLiveProcesses = 2;

    var seq = 0;
    final runtime = _FakeRuntime(
      () => _FakeAgent((agent, method, params) async {
        switch (method) {
          case 'initialize':
            return {'protocolVersion': 1};
          case 'session/new':
            return {'sessionId': 'agy-s-${++seq}'};
          case 'session/resume':
            return {'sessionId': params['sessionId']};
          case 'session/set_config_option':
            return {};
          case 'session/prompt':
            agent.say(params['sessionId'] as String, {
              'sessionUpdate': 'agent_message_chunk',
              'content': {'type': 'text', 'text': 'ok'},
            });
            return {'stopReason': 'end_turn'};
        }
        return {};
      }),
    );

    // 1. Shorter botIdleFor drops an idle bot connection quickly.
    final bot = await AgyTransport.start(
      ClaudeLaunch(cwd: project.path, agy: true, approvesAll: true),
      runtime: runtime,
    );
    addTearDown(bot.close);
    await _runTurn(bot, 'hi');
    final botAgent = runtime.started.last;
    expect(botAgent.closed, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 160));
    expect(botAgent.closed, isTrue);

    // 2. LRU eviction at maxLiveProcesses = 2 drops the oldest idle session
    //    when a 3rd session starts, and the evicted session resumes cleanly.
    AgyTransport.botIdleFor = const Duration(minutes: 3);
    final t1 = await AgyTransport.start(
      ClaudeLaunch(cwd: project.path, agy: true, approvesAll: true),
      runtime: runtime,
    );
    final t2 = await AgyTransport.start(
      ClaudeLaunch(cwd: project.path, agy: true, approvesAll: true),
      runtime: runtime,
    );
    final t3 = await AgyTransport.start(
      ClaudeLaunch(cwd: project.path, agy: true, approvesAll: true),
      runtime: runtime,
    );
    addTearDown(() {
      t1.close();
      t2.close();
      t3.close();
    });

    await _runTurn(t1, 'first');
    final a1 = runtime.started.last;
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await _runTurn(t2, 'second');
    final a2 = runtime.started.last;
    expect(a1.closed, isFalse);
    expect(a2.closed, isFalse);

    await _runTurn(t3, 'third');
    final a3 = runtime.started.last;
    expect(a1.closed, isTrue);
    expect(a2.closed, isFalse);
    expect(a3.closed, isFalse);

    // Evicted session t1 resumes on its next turn via session/resume.
    await _runTurn(t1, 'back again');
    final a1Resumed = runtime.started.last;
    expect(a1Resumed.requests.any((r) => r.$1 == 'session/resume'), isTrue);
    expect(a2.closed, isTrue);
    expect(a3.closed, isFalse);
  });
}
