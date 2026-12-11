import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _packageRoot() {
  final cwd = Directory.current.path;
  if (File(p.join(cwd, 'sdk', 'host.ts')).existsSync()) {
    return cwd;
  }
  final nested = p.join(cwd, 'packages', 'bao_plugin_host');
  if (File(p.join(nested, 'sdk', 'host.ts')).existsSync()) {
    return nested;
  }
  throw StateError('Cannot locate packages/bao_plugin_host root from $cwd');
}

void main() {
  final root = _packageRoot();
  final examplesDir = p.join(root, 'examples');
  final hostScript = p.join(root, 'sdk', 'host.ts');

  group('Zero-plugin zero-Bun invariant', () {
    test('never resolves or spawns Bun when zero plugins are enabled', () async {
      final emptyDir = await Directory.systemTemp.createTemp('bao_zero_plugins_');
      addTearDown(() => emptyDir.delete(recursive: true));

      final runtime = BunRuntime(
        environment: {BunRuntime.envVarName: '/nonexistent/should-never-run'},
        searchStandardDirs: false,
        allowDownload: false,
      );

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [emptyDir.path]),
        runtime: runtime,
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);

      expect(await host.discover(), isEmpty);
      await host.ensureStarted();
      expect(host.isRunning, isFalse);
      expect(runtime.hasResolved, isFalse);
      expect(await host.models.listProviders(), isEmpty);
      expect(await host.kernels.listKernels(), isEmpty);

      // interceptMessages passes directly to forward without starting Bun.
      final events = await host.models
          .interceptMessages(
            const PluginModelRequest(
              providerId: 'builtin',
              model: 'claude-sonnet',
              body: {'messages': []},
            ),
            forward: (req, _) => Stream.value(
              const AnthropicSseEvent(
                event: 'message_stop',
                data: {'type': 'message_stop'},
              ),
            ),
          )
          .toList();
      expect(events, hasLength(1));
      expect(host.isRunning, isFalse);
      expect(runtime.hasResolved, isFalse);
    });

    test('never starts Bun when all discovered plugins are disabled', () async {
      final runtime = BunRuntime(
        environment: {BunRuntime.envVarName: '/nonexistent/should-never-run'},
        searchStandardDirs: false,
        allowDownload: false,
      );

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(
          searchDirs: [examplesDir],
          disabledIds: const {'echo-provider', 'demo-kernel'},
        ),
        runtime: runtime,
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);

      final discovered = await host.discover();
      expect(discovered, hasLength(2));
      expect(discovered.every((d) => !d.enabled), isTrue);

      await host.ensureStarted();
      expect(host.isRunning, isFalse);
      expect(runtime.hasResolved, isFalse);
    });
  });

  group('End-to-end Bun Host with echo-provider and demo-kernel', () {
    late PluginHost host;
    late MemoryPluginSecretStore secrets;
    late MemoryPluginStateStore stateStore;
    Uri? lastLoopbackUri;

    setUp(() async {
      secrets = MemoryPluginSecretStore();
      stateStore = MemoryPluginStateStore();
      lastLoopbackUri = null;
      host = PluginHost(
        discovery: PluginDiscoveryConfig(
          searchDirs: [examplesDir],
          pluginConfigs: const {
            'echo-provider': {'prefix': '[test-echo]', 'chunkSize': 8},
          },
        ),
        services: PluginHostServices(
          secrets: secrets,
          state: stateStore,
          openLoopback: ({
            required pluginId,
            required authorizeUrl,
            callbackPath,
            port,
            timeout,
          }) async {
            lastLoopbackUri = authorizeUrl;
            return LoopbackAuthResult(
              callbackUrl: Uri.parse(
                'http://127.0.0.1:4321${callbackPath ?? '/callback'}?code=abc123&state=demo',
              ),
              queryParameters: const {'code': 'abc123', 'state': 'demo'},
            );
          },
        ),
        hostScriptPath: hostScript,
      );
      await host.ensureStarted();
    });

    tearDown(() async {
      await host.dispose();
    });

    test('loads both example plugins in one resident Bun process', () async {
      expect(host.isRunning, isTrue);

      final providers = await host.models.listProviders();
      expect(providers.map((p) => p.id), ['echo']);
      expect(providers.single.supportsAuth, isTrue);
      expect(providers.single.supportsQuota, isTrue);

      final models = await host.models.listModels('echo');
      expect(models.map((m) => m.id), ['echo-1', 'echo-fast']);
      expect(models.first.contextWindow, 200000);

      final kernels = await host.kernels.listKernels();
      expect(kernels.map((k) => k.id), ['demo-agent']);
      expect(kernels.single.capabilities.supportsApproval, isTrue);
      expect(kernels.single.capabilities.supportsHandoff, isTrue);
      expect(kernels.single.capabilities.models.map((m) => m.id), [
        'demo-pro',
        'demo-fast',
      ]);
    });

    test('auth.openLoopback, secrets, quota, and refresh work end-to-end', () async {
      final beforeQuota = await host.models.getQuota('echo');
      expect(beforeQuota?.plan, 'free');

      final login = await host.models.authLogin(
        'echo',
        params: const {'useLoopback': true},
      );
      expect(lastLoopbackUri?.host, 'echo.local');
      expect(login.accountId, 'echo-user-abc123');
      expect(login.accessToken, 'echo-tok-abc123');
      expect(await secrets.get('echo-provider', 'access_token'), 'echo-tok-abc123');
      // Secret isolation: another plugin cannot see echo-provider's secret.
      expect(await secrets.get('demo-kernel', 'access_token'), isNull);

      final afterQuota = await host.models.getQuota('echo');
      expect(afterQuota?.plan, 'pro');
      expect(afterQuota?.windows.first.usedPercent, 12.5);

      final refreshed = await host.models.authRefresh(
        'echo',
        accountId: login.accountId,
        refreshToken: login.refreshToken,
      );
      expect(refreshed.accessToken, 'refreshed:echo-ref-abc123');
    });

    test('echo-provider streams Anthropic SSE through models.intercept onion', () async {
      final request = const PluginModelRequest(
        providerId: 'echo',
        model: 'echo-1',
        body: {
          'model': 'echo-1',
          'messages': [
            {'role': 'user', 'content': 'hello algebraic effects'},
          ],
        },
      );

      final sseEvents = await host.models.messages(request).toList();
      expect(sseEvents.first.event, 'message_start');
      expect(sseEvents.last.event, 'message_stop');

      final assembled = await host.models.messagesJson(request);
      final text = ((assembled['content'] as List).first as Map)['text'] as String;
      expect(text, contains('[test-echo]'));
      expect(text, contains('model=echo-1'));
      expect(text, contains('intercepted=true'));
      expect(text, contains('hello algebraic effects'));

      // Verify SSE wire byte formatting.
      final rawBytes = await host.models
          .messagesSseBytes(request)
          .expand((b) => b)
          .toList();
      final wireText = utf8.decode(rawBytes);
      expect(wireText, contains('event: message_start\n'));
      expect(wireText, contains('event: content_block_delta\n'));
      expect(wireText, contains('event: message_stop\n'));

      // EffectTrace captured intercept + forward + stream spans.
      final trace = host.effectTrace.recent();
      expect(trace.any((e) => e.kind == EffectKind.intercept), isTrue);
      expect(trace.any((e) => e.kind == EffectKind.forward), isTrue);
      expect(trace.any((e) => e.kind == EffectKind.stream), isTrue);
    });

    test('models.intercept supports short-circuit reply and error cut', () async {
      // Short-circuit reply without calling provider.
      final shortCircuit = await host.models.messagesJson(
        const PluginModelRequest(
          providerId: 'echo',
          model: 'echo-1',
          body: {
            'messages': [
              {'role': 'user', 'content': 'please [short-circuit] now'},
            ],
          },
        ),
      );
      final text = ((shortCircuit['content'] as List).first as Map)['text'];
      expect(text, '[short-circuit-reply]');

      // Error cut throws structured PluginHostException.
      await expectLater(
        host.models
            .messages(
              const PluginModelRequest(
                providerId: 'echo',
                model: 'echo-1',
                body: {
                  'messages': [
                    {'role': 'user', 'content': 'please [block] me'},
                  ],
                },
              ),
            )
            .toList(),
        throwsA(
          isA<PluginHostException>()
              .having((e) => e.code, 'code', 'INTERCEPT_BLOCKED')
              .having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
    });

    test('model stream cancellation propagates AbortSignal to Bun', () async {
      final token = PluginCancellationToken();
      final received = <AnthropicSseEvent>[];

      final done = Completer<void>();
      host.models
          .messages(
            const PluginModelRequest(
              providerId: 'echo',
              model: 'echo-1',
              body: {
                'messages': [
                  {'role': 'user', 'content': 'slow stream'},
                ],
                'metadata': {'delayMs': 60, 'chunks': 40},
              },
            ),
            cancelToken: token,
          )
          .listen(
            (event) {
              received.add(event);
              if (received.length == 3) {
                token.cancel('user stopped');
              }
            },
            onError: (Object err) {
              if (!done.isCompleted) done.completeError(err);
            },
            onDone: () {
              if (!done.isCompleted) done.complete();
            },
          );

      await expectLater(done.future, throwsA(isA<PluginCancelledException>()));
      expect(received.length, lessThan(10));
    });

    test('demo-kernel receives cwd, handoff, proxyUrl/token and streams events', () async {
      final session = await host.kernels.createSession(
        const PluginKernelSessionOptions(
          kernelId: 'demo-agent',
          cwd: '/tmp/my-project',
          handoffMarkdown: '# Previous Context\nUser asked to refactor parser.',
          proxyUrl: 'http://127.0.0.1:54321/p/echo',
          proxyToken: 'secret-proxy-token-xyz',
          settings: {'model': 'demo-pro', 'mode': 'code'},
        ),
      );

      final events = await session
          .sendTurn(const PluginKernelTurn(id: 'turn-1', text: 'Continue task'))
          .toList();

      expect(events.whereType<PluginThinkingEvent>(), isNotEmpty);
      expect(events.whereType<PluginToolStartEvent>().first.name, 'inspect_context');

      final toolEnd = events.whereType<PluginToolEndEvent>().first;
      final summary = toolEnd.output as Map;
      expect(summary['cwd'], '/tmp/my-project');
      expect(summary['hasHandoff'], isTrue);
      expect(summary['hasProxyUrl'], isTrue);
      expect(summary['proxyUrl'], 'http://127.0.0.1:54321/p/echo');
      expect(summary['hasProxyToken'], isTrue);

      final combinedText = events
          .whereType<PluginTextEvent>()
          .map((e) => e.text)
          .join();
      expect(combinedText, contains('Continue task'));
      expect(combinedText, contains('Previous Context'));
      expect(combinedText, contains('http://127.0.0.1:54321/p/echo'));

      final usage = events.whereType<PluginUsageEvent>().single;
      expect(usage.inputTokens, 64);
      expect(usage.outputTokens, 32);
      expect(events.last, isA<PluginDoneEvent>());

      await session.dispose();
      expect(
        await stateStore.get('demo-kernel', 'lastDisposedSession'),
        session.sessionId,
      );
    });

    test('demo-kernel session.ask suspends for host approval and denial', () async {
      final seenRequests = <PluginAskRequest>[];
      var allowNext = true;

      final session = await host.kernels.createSession(
        PluginKernelSessionOptions(
          kernelId: 'demo-agent',
          cwd: '/tmp/project',
          onAsk: (req) async {
            seenRequests.add(req);
            await Future<void>.delayed(const Duration(milliseconds: 40));
            return allowNext
                ? const PluginAskResponse.approval(decision: 'allow_once')
                : const PluginAskResponse.approval(
                    decision: 'deny',
                    message: 'Not allowed in test',
                  );
          },
        ),
      );
      addTearDown(session.dispose);

      // 1. Approved branch
      allowNext = true;
      final approvedEvents = await session
          .sendTurn(const PluginKernelTurn(id: 't-approve', text: 'Run [approve]'))
          .toList();
      expect(seenRequests, hasLength(1));
      expect(seenRequests.first.toolName, 'shell_exec');
      expect(seenRequests.first.command, 'echo hello-from-demo-kernel');
      final approvedToolEnd = approvedEvents.whereType<PluginToolEndEvent>().single;
      expect(approvedToolEnd.isError, isFalse);
      expect(
        approvedEvents.whereType<PluginTextEvent>().map((e) => e.text).join(),
        contains('approved (allow_once)'),
      );

      // 2. Denied branch
      allowNext = false;
      final deniedEvents = await session
          .sendTurn(const PluginKernelTurn(id: 't-deny', text: 'Run [approve]'))
          .toList();
      final deniedToolEnd = deniedEvents.whereType<PluginToolEndEvent>().single;
      expect(deniedToolEnd.isError, isTrue);
      expect(
        deniedEvents.whereType<PluginTextEvent>().map((e) => e.text).join(),
        contains('Not allowed in test'),
      );
    });

    test('demo-kernel cancelTurn propagates AbortSignal to stop running turn', () async {
      final session = await host.kernels.createSession(
        const PluginKernelSessionOptions(kernelId: 'demo-agent'),
      );
      addTearDown(session.dispose);

      final received = <PluginKernelEvent>[];
      final done = Completer<void>();

      session
          .sendTurn(const PluginKernelTurn(id: 't-slow', text: 'Run [slow]'))
          .listen(
            (event) {
              received.add(event);
              if (event is PluginTextEvent && received.length >= 2) {
                unawaited(session.cancelTurn('t-slow', reason: 'Stop slow turn'));
              }
            },
            onError: (Object err) {
              if (!done.isCompleted) done.completeError(err);
            },
            onDone: () {
              if (!done.isCompleted) done.complete();
            },
          );

      await expectLater(done.future, throwsA(isA<PluginCancelledException>()));
      expect(received.whereType<PluginTextEvent>().length, lessThan(10));
    });
  });

  group('Multi-layer onion interception, backpressure, and crash auto-restart', () {
    late Directory customPluginsDir;

    setUp(() async {
      customPluginsDir = await Directory.systemTemp.createTemp(
        'bao_custom_plugins_',
      );
    });

    tearDown(() async {
      if (customPluginsDir.existsSync()) {
        await customPluginsDir.delete(recursive: true);
      }
    });

    Future<void> writeTempPlugin(
      String id,
      String code, {
      Map<String, Object?> contributes = const {},
    }) async {
      final dir = Directory(p.join(customPluginsDir.path, id))..createSync();
      await File(p.join(dir.path, 'plugin.json')).writeAsString(
        jsonEncode({
          'id': id,
          'name': id,
          'version': '0.1.0',
          'main': 'index.ts',
          'contributes': contributes,
        }),
      );
      await File(p.join(dir.path, 'index.ts')).writeAsString(code);
    }

    test('multi-layer onion executes outer->inner->provider->inner->outer and intercepts built-in forward', () async {
      await writeTempPlugin('outer-layer', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.intercept('*', async function* (req, next) {
    const rewritten = {
      ...req,
      headers: {
        ...(req.headers ?? {}),
        'x-order': ((req.headers?.['x-order'] ?? '') + 'outer-pre>'),
      },
    };
    const stream = await next(rewritten);
    for await (const ev of stream) {
      if (ev.event === 'content_block_stop') {
        yield {
          event: 'content_block_delta',
          data: {
            index: ev.data?.index ?? 0,
            delta: { type: 'text_delta', text: '|outer-post' },
          },
        };
      }
      yield ev;
    }
  }, { priority: 10 });
}
''');

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(
          searchDirs: [examplesDir, customPluginsDir.path],
        ),
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      // 1. Built-in Dart terminal forward wrapped by outer-layer interceptor.
      String? seenOrderHeader;
      final builtinMessage = await AnthropicSseAssembler.collect(
        host.models.interceptMessages(
          const PluginModelRequest(
            providerId: 'builtin-anthropic',
            model: 'claude-sonnet',
            body: {'messages': []},
          ),
          forward: (req, _) {
            seenOrderHeader = req.headers['x-order'];
            return Stream.fromIterable(const [
              AnthropicSseEvent(
                event: 'message_start',
                data: {
                  'message': {'id': 'm_builtin', 'model': 'claude-sonnet'},
                },
              ),
              AnthropicSseEvent(
                event: 'content_block_start',
                data: {'index': 0, 'content_block': {'type': 'text', 'text': ''}},
              ),
              AnthropicSseEvent(
                event: 'content_block_delta',
                data: {
                  'index': 0,
                  'delta': {'type': 'text_delta', 'text': 'builtin'},
                },
              ),
              AnthropicSseEvent(event: 'content_block_stop', data: {'index': 0}),
              AnthropicSseEvent(event: 'message_stop', data: {'type': 'message_stop'}),
            ]);
          },
        ),
      );

      expect(seenOrderHeader, 'outer-pre>');
      expect(
        ((builtinMessage['content'] as List).first as Map)['text'],
        'builtin|outer-post',
      );

      // 2. Plugin provider wrapped by BOTH outer-layer (priority 10) AND echo-provider (priority 0).
      final pluginMessage = await host.models.messagesJson(
        const PluginModelRequest(
          providerId: 'echo',
          model: 'echo-1',
          body: {
            'messages': [
              {'role': 'user', 'content': 'onion'},
            ],
          },
        ),
      );
      final text = ((pluginMessage['content'] as List).first as Map)['text'] as String;
      expect(text, contains('intercepted=true'));
      expect(text, contains('|outer-post'));
    });

    test('credit backpressure halts Bun generator when Dart subscriber pauses', () async {
      await writeTempPlugin('bp-provider', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('bp', {
    label: 'Backpressure Provider',
    async *messages(req) {
      let produced = 0;
      for (let i = 0; i < 12; i++) {
        produced++;
        await ctx.state.set('produced', produced);
        yield {
          event: 'content_block_delta',
          data: { index: 0, delta: { type: 'text_delta', text: 'item-' + i } },
        };
      }
      yield { event: 'message_stop', data: { type: 'message_stop' } };
    },
  });
}
''');

      final stateStore = MemoryPluginStateStore();
      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        services: PluginHostServices(state: stateStore),
        hostScriptPath: hostScript,
        defaultStreamCredit: 2,
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      final received = <AnthropicSseEvent>[];
      final firstChunkArrived = Completer<void>();
      final streamDone = Completer<void>();

      late final StreamSubscription<AnthropicSseEvent> sub;
      sub = host.models
          .messages(
            const PluginModelRequest(
              providerId: 'bp',
              model: 'bp-1',
              body: {},
            ),
          )
          .listen(
            (event) {
              received.add(event);
              if (received.length == 1) {
                sub.pause();
                firstChunkArrived.complete();
              }
            },
            onError: streamDone.completeError,
            onDone: streamDone.complete,
          );

      await firstChunkArrived.future;
      await Future<void>.delayed(const Duration(milliseconds: 150));

      // With initialCredit=2 and subscriber paused after chunk 1, Bun MUST NOT
      // race ahead to produce all 12 items!
      final producedWhilePaused =
          (await stateStore.get('bp-provider', 'produced')) as int? ?? 0;
      expect(producedWhilePaused, lessThanOrEqualTo(3));

      sub.resume();
      await streamDone.future;

      expect(received, hasLength(13)); // 12 deltas + message_stop
      expect(await stateStore.get('bp-provider', 'produced'), 12);
    });

    test('detects unexpected Bun crash, fails active call, and auto-restarts', () async {
      await writeTempPlugin('crasher', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('crasher', {
    label: 'Crasher',
    async listModels(params) {
      if (params.apiKey === 'trigger-crash') {
        setTimeout(() => process.exit(42), 10);
        await new Promise(() => {});
      }
      return [{ id: 'alive-model', label: 'Alive' }];
    },
    async *messages() {
      yield { event: 'message_stop', data: { type: 'message_stop' } };
    },
  });
}
''');

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        hostScriptPath: hostScript,
        restartBackoff: const Duration(milliseconds: 100),
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      final initialModels = await host.models.listModels('crasher');
      expect(initialModels.single.id, 'alive-model');

      final restarted = host.stateChanges
          .where((s) => s == PluginHostState.running)
          .first;

      await expectLater(
        host.models.listModels('crasher', apiKey: 'trigger-crash'),
        throwsA(isA<PluginHostCrashedException>()),
      );

      // Wait for automatic restart to finish and reload plugins.
      await restarted.timeout(const Duration(seconds: 10));
      expect(host.restartCount, greaterThanOrEqualTo(1));
      expect(host.isRunning, isTrue);

      final recoveredModels = await host.models.listModels('crasher');
      expect(recoveredModels.single.id, 'alive-model');
    });

    test('AsyncLocalStorage isolates concurrent plugin secrets and state contexts', () async {
      await writeTempPlugin('plugin-a', '''
import { createTextSseEvents, type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('prov-a', {
    label: 'Provider A',
    async *messages(req) {
      await ctx.secrets.set('tok', 'secret-A');
      await ctx.state.set('who', 'A');
      await new Promise((r) => setTimeout(r, 25));
      const tok = await ctx.secrets.get('tok');
      const who = await ctx.state.get<string>('who');
      yield* createTextSseEvents({
        model: req.model,
        chunks: [tok + ':' + who],
      });
    },
  });
}
''');

      await writeTempPlugin('plugin-b', '''
import { createTextSseEvents, type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('prov-b', {
    label: 'Provider B',
    async *messages(req) {
      await ctx.secrets.set('tok', 'secret-B');
      await ctx.state.set('who', 'B');
      await new Promise((r) => setTimeout(r, 10));
      const tok = await ctx.secrets.get('tok');
      const who = await ctx.state.get<string>('who');
      yield* createTextSseEvents({
        model: req.model,
        chunks: [tok + ':' + who],
      });
    },
  });
}
''');

      final secrets = MemoryPluginSecretStore();
      final stateStore = MemoryPluginStateStore();
      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        services: PluginHostServices(secrets: secrets, state: stateStore),
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      final results = await Future.wait([
        host.models.messagesJson(
          const PluginModelRequest(
            providerId: 'prov-a',
            model: 'm-a',
            body: {},
          ),
        ),
        host.models.messagesJson(
          const PluginModelRequest(
            providerId: 'prov-b',
            model: 'm-b',
            body: {},
          ),
        ),
      ]);

      expect(((results[0]['content'] as List).first as Map)['text'], 'secret-A:A');
      expect(((results[1]['content'] as List).first as Map)['text'], 'secret-B:B');
      expect(await secrets.get('plugin-a', 'tok'), 'secret-A');
      expect(await secrets.get('plugin-b', 'tok'), 'secret-B');
    });

    test('interceptor breaking early from first next() can fallback to second next() without self-aborting', () async {
      await writeTempPlugin('fallback-chain', '''
import { createTextSseEvents, type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('retry-prov', {
    label: 'Retry Provider',
    async *messages(req, { signal }) {
      const attempt = String(req.headers?.['x-attempt'] ?? '1');
      if (attempt === '1') {
        signal.addEventListener('abort', () => {
          void ctx.state.set('firstAborted', true);
        });
        async function* slowChunks() {
          for (let i = 0; i < 10; i++) {
            yield 'bad-chunk-' + i;
            await new Promise((r) => setTimeout(r, 60));
          }
        }
        yield* createTextSseEvents({
          model: req.model,
          chunks: slowChunks(),
        });
        return;
      }
      yield* createTextSseEvents({
        model: req.model,
        chunks: ['fallback-ok'],
      });
    },
  });

  ctx.models.intercept('retry-prov/*', async function* (req, next) {
    const first = await next({
      ...req,
      headers: { ...(req.headers ?? {}), 'x-attempt': '1' },
    });
    for await (const ev of first) {
      if (ev.event === 'content_block_delta') {
        // Early break closes first forward stream; must NOT abort outer interceptor!
        break;
      }
    }
    const second = await next({
      ...req,
      headers: { ...(req.headers ?? {}), 'x-attempt': '2' },
    });
    for await (const ev of second) {
      yield ev;
    }
  });
}
''');

      final stateStore = MemoryPluginStateStore();
      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        services: PluginHostServices(state: stateStore),
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      final assembled = await host.models.messagesJson(
        const PluginModelRequest(
          providerId: 'retry-prov',
          model: 'm1',
          body: {},
        ),
      );
      expect(((assembled['content'] as List).first as Map)['text'], 'fallback-ok');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await stateStore.get('fallback-chain', 'firstAborted'), isTrue);
    });

    test('immediate pause() and immediate cancel() on messages() enforce backpressure and prevent leaks', () async {
      await writeTempPlugin('imm-bp', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('imm', {
    label: 'Immediate Pause/Cancel Provider',
    async *messages(req) {
      const key = String(req.headers?.['x-key'] ?? 'produced');
      let count = 0;
      for (let i = 0; i < 12; i++) {
        count++;
        await ctx.state.set(key, count);
        yield {
          event: 'content_block_delta',
          data: { index: 0, delta: { type: 'text_delta', text: 'c' + i } },
        };
      }
      yield { event: 'message_stop', data: { type: 'message_stop' } };
    },
  });
}
''');

      final stateStore = MemoryPluginStateStore();
      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        services: PluginHostServices(state: stateStore),
        hostScriptPath: hostScript,
        defaultStreamCredit: 2,
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      // 1. Immediate pause() right after listen()
      final pausedReceived = <AnthropicSseEvent>[];
      final pausedDone = Completer<void>();
      final pauseSub = host.models
          .messages(
            const PluginModelRequest(
              providerId: 'imm',
              model: 'm1',
              body: {},
              headers: {'x-key': 'pausedCount'},
            ),
          )
          .listen(
            pausedReceived.add,
            onError: pausedDone.completeError,
            onDone: pausedDone.complete,
          );
      pauseSub.pause();

      await Future<void>.delayed(const Duration(milliseconds: 150));
      final producedWhilePaused =
          (await stateStore.get('imm-bp', 'pausedCount')) as int? ?? 0;
      expect(producedWhilePaused, lessThanOrEqualTo(2));
      expect(pausedReceived, isEmpty);

      pauseSub.resume();
      await pausedDone.future;
      expect(pausedReceived, hasLength(13));

      // 2. Immediate cancel() right after listen()
      final cancelSub = host.models
          .messages(
            const PluginModelRequest(
              providerId: 'imm',
              model: 'm1',
              body: {},
              headers: {'x-key': 'cancelledCount'},
            ),
          )
          .listen((_) {});
      await cancelSub.cancel();

      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(await stateStore.get('imm-bp', 'cancelledCount'), isNull);
    });

    test('callRpc cancelled during host startup does not dispatch RPC to Bun', () async {
      await writeTempPlugin('slow-activate', '''
import { type PluginContext } from '@baocode/api';

export async function activate(ctx: PluginContext) {
  await new Promise((r) => setTimeout(r, 120));
  ctx.models.provide('slow-prov', {
    label: 'Slow Activate',
    async listModels() {
      await ctx.state.set('listModelsRan', true);
      return [{ id: 'm1' }];
    },
    async *messages() {
      yield { event: 'message_stop', data: { type: 'message_stop' } };
    },
  });
}
''');

      final stateStore = MemoryPluginStateStore();
      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        services: PluginHostServices(state: stateStore),
        hostScriptPath: hostScript,
      );
      addTearDown(host.dispose);

      final token = PluginCancellationToken();
      final callFuture = host.models.listModels('slow-prov', cancelToken: token);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      token.cancel('cancelled mid-startup');

      await expectLater(callFuture, throwsA(isA<PluginCancelledException>()));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(await stateStore.get('slow-activate', 'listModelsRan'), isNull);
    });

    test('non-serializable BigInt/circular payloads return SERIALIZATION_ERROR instead of hanging', () async {
      await writeTempPlugin('bad-json', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.models.provide('bad-json', {
    label: 'Bad JSON',
    async listModels() {
      return [{ id: 'm1', metadata: { big: 42n } as unknown as Record<string, unknown> }];
    },
    async *messages() {
      const circular: Record<string, unknown> = {};
      circular.self = circular;
      yield {
        event: 'content_block_delta',
        data: { broken: circular },
      };
    },
  });
}
''');

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        hostScriptPath: hostScript,
        rpcTimeout: const Duration(seconds: 5),
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      await expectLater(
        host.models.listModels('bad-json'),
        throwsA(
          isA<PluginHostException>().having(
            (e) => e.code,
            'code',
            'SERIALIZATION_ERROR',
          ),
        ),
      );

      await expectLater(
        host.models
            .messages(
              const PluginModelRequest(
                providerId: 'bad-json',
                model: 'm1',
                body: {},
              ),
            )
            .toList(),
        throwsA(
          isA<PluginHostException>().having(
            (e) => e.code,
            'code',
            'SERIALIZATION_ERROR',
          ),
        ),
      );
    });

    test('abort unwinds hanging uncooperative generator and crash clears KernelPluginBridge sessions', () async {
      await writeTempPlugin('hang-and-crash', '''
import { type PluginContext } from '@baocode/api';

export function activate(ctx: PluginContext) {
  ctx.kernels.provide('hang-kernel', {
    label: 'Hang Kernel',
    createSession() {
      return {
        async *send(turn) {
          if (turn.text === 'hang') {
            yield { type: 'text', text: 'before-hang' };
            // Deliberately ignores AbortSignal and hangs forever.
            await new Promise(() => {});
          }
          if (turn.text === 'crash') {
            setTimeout(() => process.exit(42), 10);
            await new Promise(() => {});
          }
          yield { type: 'text', text: 'still-alive' };
          yield { type: 'done' };
        },
      };
    },
  });
}
''');

      final host = PluginHost(
        discovery: PluginDiscoveryConfig(searchDirs: [customPluginsDir.path]),
        hostScriptPath: hostScript,
        restartBackoff: const Duration(milliseconds: 100),
      );
      addTearDown(host.dispose);
      await host.ensureStarted();

      final session = await host.kernels.createSession(
        const PluginKernelSessionOptions(kernelId: 'hang-kernel'),
      );
      expect(host.kernels.activeSessionCount, 1);

      // 1. Cancel a turn whose generator ignores AbortSignal completely.
      final token = PluginCancellationToken();
      final firstText = Completer<void>();
      final turnDone = Completer<void>();
      session
          .sendTurn(
            const PluginKernelTurn(id: 't-hang', text: 'hang'),
            cancelToken: token,
          )
          .listen(
            (ev) {
              if (ev is PluginTextEvent && !firstText.isCompleted) {
                firstText.complete();
              }
            },
            onError: (Object err) {
              if (!turnDone.isCompleted) turnDone.completeError(err);
            },
            onDone: () {
              if (!turnDone.isCompleted) turnDone.complete();
            },
          );

      await firstText.future;
      token.cancel('force stop hanging generator');
      await expectLater(
        turnDone.future.timeout(const Duration(seconds: 2)),
        throwsA(isA<PluginCancelledException>()),
      );

      // Wait briefly for Bun's iterator.return() timeout fallback (250ms) and verify host still responds.
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final okEvents = await session
          .sendTurn(const PluginKernelTurn(id: 't-ok', text: 'ping'))
          .toList();
      expect(okEvents.whereType<PluginTextEvent>().single.text, 'still-alive');

      // 2. Crash Bun and verify KernelPluginBridge clears stale session bindings.
      final restarted = host.stateChanges
          .where((s) => s == PluginHostState.running)
          .first;
      await expectLater(
        session
            .sendTurn(const PluginKernelTurn(id: 't-crash', text: 'crash'))
            .toList(),
        throwsA(isA<PluginHostCrashedException>()),
      );
      expect(host.kernels.activeSessionCount, 0);

      await restarted.timeout(const Duration(seconds: 10));
      expect(host.isRunning, isTrue);
    });
  });
}
