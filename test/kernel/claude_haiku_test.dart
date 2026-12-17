import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/testing.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:bao_remote/client.dart' show RpcCancelled;
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/claude_code/claude_core_setting.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:baocode/kernel/claude_code/claude_haiku.dart';
import 'package:baocode/kernel/claude_code/claude_haiku_io.dart'
    show claudeHaikuBuiltinOnly;
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart';
import 'package:baocode/network/network_proxy_io.dart';
import 'package:baocode/network/proxy_settings.dart';
import 'package:path/path.dart' as p;

import 'fake_antigravity_plugin_manager.dart';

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

  group('plugin auxiliaryPrompt routing', () {
    late ModelProviders previousProviders;
    late KernelPluginManager? previousPlugins;

    setUp(() {
      previousProviders = ModelProviders.current;
      previousPlugins = KernelPluginManager.current;
      ModelProviders.current = ModelProviders.memory();
    });

    tearDown(() {
      ModelProviders.current = previousProviders;
      KernelPluginManager.current = previousPlugins;
    });

    test(
      'timeClaudeAnswer routes @plugin:antigravity/<model> and remapped legacy '
      '@agy/<model> through KernelPluginManager.auxiliaryPrompt',
      () async {
        final calls = <Map<String, Object?>>[];
        KernelPluginManager.current = FakeAntigravityPluginManager(
          onAuxiliaryPrompt:
              (
                id, {
                required prompt,
                systemPrompt,
                model,
                effort,
                maxTokens,
                cwd,
                cancel,
              }) async {
                calls.add({
                  'id': id,
                  'prompt': prompt,
                  'systemPrompt': systemPrompt,
                  'model': model,
                  'cwd': cwd,
                });
                return '1 2 3 4 5';
              },
        );

        final direct = await timeClaudeAnswer(
          'Do exactly as asked.',
          'Output 1 2 3 4 5',
          model: '@plugin:antigravity/gemini-3.8-flash',
          location: 'ssh://dev/home/me/app',
        );
        expect(direct.text, '1 2 3 4 5');
        expect(calls.single, {
          'id': 'antigravity',
          'prompt': 'Output 1 2 3 4 5',
          'systemPrompt': 'Do exactly as asked.',
          'model': 'gemini-3.8-flash',
          'cwd': 'ssh://dev/home/me/app',
        });

        final store = <String, Object?>{
          ModelProviders.providersKey: [
            {
              'id': 'agy',
              'name': 'Antigravity',
              'protocol': 'antigravity-cli',
              'models': [
                {'id': 'gemini-3.8-flash'},
              ],
            },
          ],
        };
        ModelProviders.current = ModelProviders(
          read: (k) => store[k],
          write: (k, v) async => store[k] = v,
        );
        final legacy = await askClaudeHaiku(
          'Be brief.',
          'Title?',
          model: '@agy/gemini-3.8-flash',
          exact: true,
        );
        expect(legacy, '1 2 3 4 5');
        expect(calls, hasLength(2));
        expect(calls.last['id'], 'antigravity');
        expect(calls.last['model'], 'gemini-3.8-flash');
      },
    );

    test(
      'maps cancellation and missing/empty plugin replies to haiku errors',
      () async {
        KernelPluginManager.current = FakeAntigravityPluginManager(
          onAuxiliaryPrompt: (
            id, {
            required prompt,
            systemPrompt,
            model,
            effort,
            maxTokens,
            cwd,
            cancel,
          }) async => throw const RpcCancelled(),
        );
        await expectLater(
          () =>
              timeClaudeAnswer('', 'hi', model: '@plugin:antigravity/default'),
          throwsA(isA<ClaudeHaikuCancelled>()),
        );

        KernelPluginManager.current = FakeAntigravityPluginManager(
          onAuxiliaryPrompt: (
            id, {
            required prompt,
            systemPrompt,
            model,
            effort,
            maxTokens,
            cwd,
            cancel,
          }) async => '   ',
        );
        await expectLater(
          () =>
              timeClaudeAnswer('', 'hi', model: '@plugin:antigravity/default'),
          throwsA(isA<ClaudeHaikuException>()),
        );

        KernelPluginManager.current = null;
        await expectLater(
          () =>
              timeClaudeAnswer('', 'hi', model: '@plugin:antigravity/default'),
          throwsA(isA<ClaudeHaikuException>()),
        );
      },
    );
  });
}
