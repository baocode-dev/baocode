import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/claude_code/claude_haiku_io.dart'
    show claudeHaikuBuiltinOnly, timeAgyAnswer;
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:path/path.dart' as p;

void main() {
  test("on BaoCode's own core where Antigravity's is in it: the provider's, "
      'one of its roles, or the model asked for', () {
    ModelProviders providers(Map<String, Object?> roles) =>
        ModelProviders.memory(
          providers: [
            ModelProvider.fromJson({
              'id': 'ds',
              'name': 'DeepSeek',
              'protocol': 'anthropic',
              'baseUrl': 'https://example.com',
              'roles': roles,
            })!,
            ModelProvider.fromJson({
              'id': 'ag',
              'name': 'Antigravity',
              'protocol': 'antigravity',
            })!,
          ],
        );
    Map<String, String> at(String id) => {
      'ANTHROPIC_BASE_URL': 'http://127.0.0.1:4000/p/$id',
    };
    bool builtin(
      Map<String, String>? env,
      String? model, [
      Map<String, Object?> roles = const {},
    ]) => claudeHaikuBuiltinOnly(env, model, providers: providers(roles));

    expect(builtin(at('ds'), 'deepseek-v4'), isFalse);
    expect(builtin(null, null), isFalse);
    expect(builtin(at('ag'), 'gemini-4-neon'), isTrue);
    expect(builtin(at('ds'), 'x', {'haiku': '@ag/gemini-4-neon'}), isTrue);
    expect(builtin(at('ds'), 'x', {'subagent': '@ag/gemini-4-neon'}), isTrue);
    expect(builtin(null, '@ag/gemini-4-neon'), isTrue);
  });

  test('a question alone goes on stdin, its answer one JSON result', () {
    final arguments = claudeHaikuArguments('Be brief.');
    expect(arguments, isNot(contains('--input-format')));
    expect(arguments.join(' '), contains('--output-format json'));
    // No tools.
    expect(
      arguments.sublist(
        arguments.indexOf('--tools'),
        2 + arguments.indexOf('--tools'),
      ),
      ['--tools', ''],
    );
  });

  test('with pictures, a stream-json message: each after a line naming '
      'it, the question last; still no tools', () {
    final arguments = claudeHaikuArguments('Be brief.', message: true);
    expect(
      arguments.join(' '),
      contains('--input-format stream-json --output-format stream-json'),
    );
    expect(arguments, contains('--verbose'));
    expect(arguments, contains('--tools'));

    final image = ImageAttachment(
      bytes: Uint8List.fromList([1, 2, 3]),
      mediaType: 'image/png',
    );
    final message = jsonDecode(
      claudeHaikuMessage('What is it?', [(name: '1/shot.png', image: image)]),
    ) as Map<String, Object?>;
    expect(message['type'], 'user');
    expect((message['message']! as Map)['content'], [
      {'type': 'text', 'text': '[Picture: 1/shot.png]'},
      {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': 'image/png',
          'data': base64Encode([1, 2, 3]),
        },
      },
      {'type': 'text', 'text': 'What is it?'},
    ]);
  });

  test('with tools, those alone, some turns, and the folders it may read', () {
    const tools = ClaudeHaikuTools(
      directory: '/work/app',
      readable: ['/Users/me/BaoCode/Stash'],
      maxTurns: 16,
    );
    final arguments = claudeHaikuArguments('Be brief.', tools: tools);
    expect(
      arguments.sublist(
        arguments.indexOf('--tools'),
        2 + arguments.indexOf('--tools'),
      ),
      ['--tools', 'Read'],
    );
    expect(arguments.join(' '), contains('--max-turns 16'));
    expect(tools.settings, {
      'permissions': {
        'allow': ['Read(//Users/me/BaoCode/Stash/**)'],
      },
    });
    expect(const ClaudeHaikuTools().settings, isEmpty);
  });

  test('the answer is read from verbose output\'s array of events, not '
      'taken from stderr', () {
    final output = jsonEncode([
      {'type': 'system', 'subtype': 'init'},
      {'type': 'assistant'},
      {'type': 'result', 'is_error': false, 'result': 'Tidied.'},
    ]);
    expect(
      claudeHaikuAnswer(output, '[claude-code:unrecognized_model] {}', 0),
      'Tidied.',
    );
    expect(
      () => claudeHaikuAnswer('[{"type":"system"}]', 'It broke.', 1),
      throwsA(
        isA<ClaudeHaikuException>().having(
          (e) => e.message,
          'message',
          'It broke.',
        ),
      ),
    );
  });

  group('on BaoCode\'s own core', () {
    late FakeApi api;
    late Directory root;
    final previous = ModelProviders.current;

    setUp(() async {
      // The upstreams' proxy is in this isolate: real sockets, not the test
      // binding's 400s.
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      root = Directory.systemTemp.createTempSync('baocode-haiku-');
      api = await FakeApi.start(errands: (_) => Reply.text('Short answer'));
      // The machine's own setup: a key and a Haiku of its own.
      ClaudeEnvironment.use({
        'HOME': root.path,
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
        'ANTHROPIC_API_KEY': 'sk-user',
        'ANTHROPIC_BASE_URL': api.baseUrl,
        'ANTHROPIC_DEFAULT_HAIKU_MODEL': 'user-haiku',
        ClaudeEnvironment.dataPathVariable: p.join(root.path, 'config'),
      });
      NetworkProxy.instance.follow(
        ValueNotifier(0),
        (key) => key == ProxyMode.settingKey ? ProxyMode.off.value : null,
      );
      ClaudeCore.current = () => ClaudeCore.builtin;
    });

    tearDown(() async {
      ModelProviders.current = previous;
      ClaudeEnvironment.use(null);
      await api.close();
      root.deleteSync(recursive: true);
    });

    test('no upstream: not asked of the machine\'s own setup', () async {
      ModelProviders.current = ModelProviders.memory();
      await expectLater(
        askClaudeHaiku('Be brief.', 'hi'),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (error) => error.message,
            'message',
            ClaudeCore.noModel,
          ),
        ),
      );
      expect(api.headers, isEmpty);
    });

    test('no model of an upstream given: the first upstream\'s Haiku, '
        'with its key', () async {
      ModelProviders.current = ModelProviders.memory(
        providers: [
          ModelProvider(
            id: 'up',
            name: 'Upstream',
            baseUrl: api.baseUrl,
            auth: ProviderAuth.apiKey,
            models: const [
              ProviderModel(id: 'big'),
              ProviderModel(id: 'small'),
            ],
            roles: const ProviderRoles(haiku: 'small'),
          ),
        ],
      );
      await ModelProviders.current.setKey('up', 'sk-up');
      expect(await askClaudeHaiku('Be brief.', 'hi'), 'Short answer');
      expect(api.model.requests.map((r) => r.body['model']).toSet(), {'small'});
      expect(api.headers.map((h) => h['x-api-key']).toSet(), {'sk-up'});
      // Auxiliary calls must not inject commit/PR attribution reminders (#765).
      final payload = jsonEncode([for (final r in api.model.requests) r.body]);
      expect(payload, isNot(contains('Co-Authored-By')));
      expect(payload, isNot(contains('Generated with')));
    }, timeout: const Timeout(Duration(minutes: 1)));
  });

  group('Antigravity ACP model testing', () {
    late ModelProviders previousProviders;
    late AgyRuntime previousAgy;

    setUp(() {
      previousProviders = ModelProviders.current;
      previousAgy = AgyRuntime.local;
    });

    tearDown(() {
      ModelProviders.current = previousProviders;
      AgyRuntime.local = previousAgy;
    });

    test(
      'timeClaudeAnswer routes ProviderProtocol.agy through ACP, selects '
      'the model, times streamed chunks, and deletes the temporary session',
      () async {
        final runtime = _FakeAgyRuntime(
          () => _FakeAcpAgent((agent, method, params) async {
            switch (method) {
              case 'initialize':
                return {'protocolVersion': 1};
              case 'session/new':
                return {'sessionId': 'agy-test-1'};
              case 'session/set_config_option':
                return {};
              case 'session/prompt':
                final session = params['sessionId'] as String;
                agent.say(session, {
                  'sessionUpdate': 'agent_message_chunk',
                  'content': {'type': 'text', 'text': '1 2 3 '},
                });
                await Future<void>.delayed(const Duration(milliseconds: 20));
                agent.say(session, {
                  'sessionUpdate': 'agent_message_chunk',
                  'content': {'type': 'text', 'text': '4 5'},
                });
                return {
                  'stopReason': 'end_turn',
                  'usage': {'inputTokens': 20, 'outputTokens': 12},
                };
            }
            return {};
          }),
        );
        AgyRuntime.local = runtime;
        ModelProviders.current = ModelProviders.memory(
          providers: const [
            ModelProvider(
              id: 'agy',
              name: 'Antigravity',
              protocol: ProviderProtocol.agy,
              models: [ProviderModel(id: 'gemini-3.8-flash')],
            ),
          ],
        );

        final answer = await timeClaudeAnswer(
          'Do exactly as asked.',
          'Output 1 2 3 4 5',
          model: modelRef('agy', 'gemini-3.8-flash'),
        );

        expect(answer.text, '1 2 3 4 5');
        expect(answer.outputTokens, 12);
        expect(answer.lastText >= answer.firstText, isTrue);
        expect(answer.tokensPerSecond, isNotNull);
        expect(runtime.started, hasLength(1));
        final requests = runtime.started.single.requests;
        expect(requests.map((r) => r.$1).toList(), [
          'initialize',
          'session/new',
          'session/set_config_option',
          'session/prompt',
        ]);
        expect(requests[1].$2['_meta'], {
          'antigravity': {
            'systemPrompt': {'append': 'Do exactly as asked.'},
          },
        });
        expect(requests[2].$2, {
          'sessionId': 'agy-test-1',
          'configId': 'model',
          'value': 'gemini-3.8-flash',
        });
        expect(requests[3].$2, {
          'sessionId': 'agy-test-1',
          'prompt': [
            {'type': 'text', 'text': 'Output 1 2 3 4 5'},
          ],
        });
        expect(runtime.deleted, ['agy-test-1']);
        expect(runtime.started.single.closed, isTrue);
      },
    );

    test('fails instead of falling back when session/set_config_option rejects '
        'the model', () async {
      final runtime = _FakeAgyRuntime(
        () => _FakeAcpAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-bad-model'};
            case 'session/set_config_option':
              throw const AcpError(
                -32602,
                'Invalid model',
                data: {'details': 'unknown model id'},
              );
          }
          return {};
        }),
      );

      await expectLater(
        timeAgyAnswer(
          'Do exactly as asked.',
          'hi',
          model: 'no-such-model',
          runtime: runtime,
        ),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (e) => e.message,
            'message',
            'Invalid model: unknown model id',
          ),
        ),
      );
      expect(runtime.deleted, ['agy-bad-model']);
      expect(runtime.started.single.closed, isTrue);
    });

    test('rejects permission and elicitation requests during a test', () async {
      Object? permissionReply;
      Object? elicitReply;
      final runtime = _FakeAgyRuntime(
        () => _FakeAcpAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-deny'};
            case 'session/set_config_option':
              return {};
            case 'session/prompt':
              final session = params['sessionId'] as String;
              permissionReply = await agent.ask('session/request_permission', {
                'sessionId': session,
                'options': [
                  {'kind': 'allow_once', 'optionId': 'yes'},
                  {'kind': 'reject_once', 'optionId': 'no'},
                ],
              });
              elicitReply = await agent.ask('elicitation/create', {
                'sessionId': session,
                'requestedSchema': const <String, Object?>{},
              });
              agent.say(session, {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': 'ok'},
              });
              return {'stopReason': 'end_turn'};
          }
          return {};
        }),
      );

      final answer = await timeAgyAnswer(
        '',
        'hi',
        model: 'gemini-3.8-flash',
        runtime: runtime,
      );
      expect(answer.text, 'ok');
      expect(permissionReply, {
        'outcome': {'outcome': 'selected', 'optionId': 'no'},
      });
      expect(elicitReply, {'action': 'decline'});
      expect(runtime.deleted, ['agy-deny']);
    });

    test(
      'cancelling sends session/cancel, closes ACP, and cleans up',
      () async {
        final promptEntered = Completer<void>();
        final promptNeverFinishes = Completer<Object?>();
        final cancel = Completer<void>();
        final runtime = _FakeAgyRuntime(
          () => _FakeAcpAgent((agent, method, params) async {
            switch (method) {
              case 'initialize':
                return {'protocolVersion': 1};
              case 'session/new':
                return {'sessionId': 'agy-cancel'};
              case 'session/set_config_option':
                return {};
              case 'session/prompt':
                promptEntered.complete();
                return promptNeverFinishes.future;
            }
            return {};
          }),
        );

        final running = timeAgyAnswer(
          '',
          'hi',
          model: 'gemini-3.8-flash',
          cancel: cancel.future,
          runtime: runtime,
        );
        await promptEntered.future;
        cancel.complete();

        await expectLater(running, throwsA(isA<ClaudeHaikuCancelled>()));
        expect(
          runtime.started.single.requests.any((r) => r.$1 == 'session/cancel'),
          isTrue,
        );
        expect(runtime.started.single.closed, isTrue);
        expect(runtime.deleted, ['agy-cancel']);
      },
    );

    test('reports missing CLI, empty reply, and process stderr', () async {
      final notInstalled = _FakeAgyRuntime(
        () => _FakeAcpAgent((_, _, _) async => {}),
        installedVersion: null,
      );
      await expectLater(
        timeAgyAnswer('', 'hi', model: 'm', runtime: notInstalled),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (e) => e.message,
            'message',
            contains('not installed'),
          ),
        ),
      );

      final emptyReply = _FakeAgyRuntime(
        () => _FakeAcpAgent((agent, method, params) async {
          switch (method) {
            case 'initialize':
              return {'protocolVersion': 1};
            case 'session/new':
              return {'sessionId': 'agy-empty'};
            case 'session/set_config_option':
              return {};
            case 'session/prompt':
              return {'stopReason': 'end_turn'};
          }
          return {};
        }),
      );
      await expectLater(
        timeAgyAnswer('', 'hi', model: 'm', runtime: emptyReply),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (e) => e.message,
            'message',
            'Antigravity gave no answer.',
          ),
        ),
      );

      final crashed = _FakeAgyRuntime(
        () => _FakeAcpAgent((agent, method, params) async {
          if (method == 'initialize') {
            agent.crash(1, 'auth expired');
            return Completer<Object?>().future;
          }
          return {};
        }),
      );
      await expectLater(
        timeAgyAnswer('', 'hi', model: 'm', runtime: crashed),
        throwsA(
          isA<ClaudeHaikuException>().having(
            (e) => e.message,
            'message',
            'auth expired',
          ),
        ),
      );
    });
  });
}

class _FakeAcpAgent implements AcpTransport {
  _FakeAcpAgent(this.onRequest);

  final Future<Object?> Function(_FakeAcpAgent agent, String method, Map params)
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
            'error': error is AcpError
                ? {
                    'code': error.code,
                    'message': error.message,
                    if (error.data != null) 'data': error.data,
                  }
                : {'code': -32603, 'message': '$error'},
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

  void crash(int code, String stderr) {
    closed = true;
    if (!_exit.isCompleted) _exit.complete(AcpExit(code, stderr));
    unawaited(_out.close());
  }

  @override
  void close() {
    closed = true;
    if (!_exit.isCompleted) _exit.complete(const AcpExit(0));
    unawaited(_out.close());
  }
}

class _FakeAgyRuntime implements AgyRuntime {
  _FakeAgyRuntime(this.agent, {this.installedVersion = '1.5.17'});

  final _FakeAcpAgent Function() agent;
  final String? installedVersion;
  final List<_FakeAcpAgent> started = [];
  final List<String> deleted = [];

  @override
  Future<String?> version() async => installedVersion;

  @override
  Future<AcpTransport> start(String cwd) async {
    final made = agent();
    started.add(made);
    return made;
  }

  @override
  Future<void> deleteSession(String sessionId) async => deleted.add(sessionId);

  @override
  void warm() {}

  @override
  Future<String> latestVersion() async => installedVersion ?? '1.5.17';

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
