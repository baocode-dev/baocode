import 'package:bao_plugin_host/bao_plugin_host.dart';
import 'package:test/test.dart';

void main() {
  group('NdjsonCodec round-trip', () {
    final samples = <ProtocolMessage>[
      const HelloMessage(role: 'bun', bunVersion: '1.3.14'),
      const LoadPluginsMessage(
        id: 'load-1',
        plugins: [
          PluginLoadSpec(
            id: 'echo',
            name: 'Echo',
            version: '0.1.0',
            rootDir: '/tmp/echo',
            entryPath: '/tmp/echo/index.ts',
            config: {'prefix': '[e]'},
          ),
        ],
      ),
      const UnloadPluginMessage(id: 'u-1', pluginId: 'echo'),
      const ShutdownMessage(id: 'sd-1'),
      const RegisterMessage(
        pluginId: 'echo',
        kind: PluginRegistrationKind.modelProvider,
        registrationId: 'echo',
        spec: {'label': 'Echo'},
      ),
      const UnregisterMessage(
        pluginId: 'echo',
        kind: PluginRegistrationKind.kernel,
        registrationId: 'demo',
      ),
      const RpcRequestMessage(
        id: 'rpc-1',
        method: 'models.listModels',
        params: {'providerId': 'echo'},
        callId: 'c-1',
      ),
      const RpcResponseMessage(id: 'rpc-1', result: ['m1']),
      const RpcResponseMessage(
        id: 'rpc-2',
        error: PluginHostException(
          code: 'BOOM',
          message: 'failed',
          statusCode: 500,
          retryable: true,
        ),
      ),
      const StreamOpenMessage(
        id: 's-1',
        method: 'models.messages',
        params: {'k': 'v'},
        initialCredit: 16,
        callId: 'c-2',
      ),
      const StreamChunkMessage(id: 's-1', seq: 3, data: {'event': 'ping'}),
      const StreamCreditMessage(id: 's-1', credits: 8),
      const StreamEndMessage(id: 's-1'),
      const HostCallMessage(
        id: 'hc-1',
        pluginId: 'echo',
        method: 'secrets.get',
        params: {'key': 'tok'},
        callId: 'c-2',
      ),
      const HostResultMessage(id: 'hc-1', result: 'secret-val'),
      const InterceptMessage(
        id: 'ic-1',
        callId: 'c-3',
        interceptorId: 'echo:intercept:1',
        request: {'providerId': 'echo', 'model': 'echo-1', 'body': {}},
        initialCredit: 12,
      ),
      const ForwardMessage(
        id: 'fwd-1',
        parentId: 'ic-1',
        callId: 'c-3',
        request: {'providerId': 'echo', 'model': 'echo-1', 'body': {}},
        initialCredit: 12,
      ),
      const CancelMessage(id: 's-1', callId: 'c-2', reason: 'user aborted'),
      const LogMessage(level: 'info', message: 'hello', pluginId: 'echo'),
      const ProcessEventMessage(
        procId: 'proc-1',
        event: 'stdout',
        data: 'hello stdout\n',
      ),
      const ProcessEventMessage(
        procId: 'proc-1',
        event: 'stderr',
        data: 'warn stderr\n',
      ),
      const ProcessEventMessage(
        procId: 'proc-1',
        event: 'exit',
        exitCode: 0,
      ),
    ];

    for (final sample in samples) {
      test('encodes and decodes ${sample.type}', () {
        final line = NdjsonCodec.encodeLine(sample);
        expect(line.endsWith('\n'), isTrue);
        expect(line.trim().contains('\n'), isFalse);

        final decoded = NdjsonCodec.decodeLine(line);
        expect(decoded.type, sample.type);
        expect(decoded.toJson(), sample.toJson());
      });
    }

    test('rejects invalid JSON and unsupported protocol version', () {
      expect(
        () => NdjsonCodec.decodeLine('{not json'),
        throwsA(isA<ProtocolException>()),
      );
      expect(
        () => NdjsonCodec.decodeLine('{"v":99,"type":"hello","role":"bun"}'),
        throwsA(isA<ProtocolException>()),
      );
      expect(
        () => NdjsonCodec.decodeLine('{"v":1,"type":"unknown_type"}'),
        throwsA(isA<ProtocolException>()),
      );
    });
  });

  group('Credit backpressure primitives', () {
    test('InboundCreditTracker holds credits while paused and flushes on resume', () {
      final tracker = InboundCreditTracker(windowSize: 4, watermark: 2);
      expect(tracker.onChunkDelivered(paused: false), 0);
      expect(tracker.onChunkDelivered(paused: false), 2);
      expect(tracker.unacked, 0);

      // While paused, never grant credits even past watermark.
      expect(tracker.onChunkDelivered(paused: true), 0);
      expect(tracker.onChunkDelivered(paused: true), 0);
      expect(tracker.onChunkDelivered(paused: true), 0);
      expect(tracker.unacked, 3);

      // Flushing on resume grants all accumulated credits.
      expect(tracker.onResumed(), 3);
      expect(tracker.unacked, 0);
    });

    test('OutboundCreditGate suspends at zero credit and wakes on grant or cancel', () async {
      final gate = OutboundCreditGate(initialCredit: 1);
      await gate.acquire();
      expect(gate.availableCredits, 0);

      var acquired = false;
      final waiting = gate.acquire().then((_) => acquired = true);
      await Future<void>.delayed(Duration.zero);
      expect(acquired, isFalse);

      gate.grant(1);
      await waiting;
      expect(acquired, isTrue);

      final token = PluginCancellationToken();
      final cancelledFuture = gate.acquire(cancelToken: token);
      token.cancel('stop');
      await expectLater(cancelledFuture, throwsA(isA<PluginCancelledException>()));
    });
  });

  group('Model glob and SSE assembler', () {
    test('matchModelGlob handles provider/model and wildcard patterns', () {
      const wildcard = PluginModelInterceptorInfo(
        id: '1',
        pluginId: 'p',
        pattern: '*',
      );
      const providerGlob = PluginModelInterceptorInfo(
        id: '2',
        pluginId: 'p',
        pattern: 'echo/*',
      );
      const modelPrefix = PluginModelInterceptorInfo(
        id: '3',
        pluginId: 'p',
        pattern: 'claude-*',
      );

      expect(wildcard.matches('any', 'm'), isTrue);
      expect(providerGlob.matches('echo', 'echo-1'), isTrue);
      expect(providerGlob.matches('other', 'echo-1'), isFalse);
      expect(modelPrefix.matches('anthropic', 'claude-sonnet-4'), isTrue);
      expect(modelPrefix.matches('openai', 'gpt-5'), isFalse);
    });

    test('AnthropicSseAssembler folds text, thinking, and tool_use deltas', () async {
      final events = Stream<AnthropicSseEvent>.fromIterable(const [
        AnthropicSseEvent(
          event: 'message_start',
          data: {
            'type': 'message_start',
            'message': {
              'id': 'msg_1',
              'type': 'message',
              'role': 'assistant',
              'model': 'echo-1',
              'usage': {'input_tokens': 10, 'output_tokens': 0},
            },
          },
        ),
        AnthropicSseEvent(
          event: 'content_block_start',
          data: {
            'index': 0,
            'content_block': {'type': 'text', 'text': ''},
          },
        ),
        AnthropicSseEvent(
          event: 'content_block_delta',
          data: {
            'index': 0,
            'delta': {'type': 'text_delta', 'text': 'Hello '},
          },
        ),
        AnthropicSseEvent(
          event: 'content_block_delta',
          data: {
            'index': 0,
            'delta': {'type': 'text_delta', 'text': 'world!'},
          },
        ),
        AnthropicSseEvent(event: 'content_block_stop', data: {'index': 0}),
        AnthropicSseEvent(
          event: 'content_block_start',
          data: {
            'index': 1,
            'content_block': {
              'type': 'tool_use',
              'id': 'tu_1',
              'name': 'read',
              'input': <String, Object?>{},
            },
          },
        ),
        AnthropicSseEvent(
          event: 'content_block_delta',
          data: {
            'index': 1,
            'delta': {'type': 'input_json_delta', 'partial_json': '{"path":'},
          },
        ),
        AnthropicSseEvent(
          event: 'content_block_delta',
          data: {
            'index': 1,
            'delta': {'type': 'input_json_delta', 'partial_json': '"a.txt"}'},
          },
        ),
        AnthropicSseEvent(event: 'content_block_stop', data: {'index': 1}),
        AnthropicSseEvent(
          event: 'message_delta',
          data: {
            'delta': {'stop_reason': 'tool_use'},
            'usage': {'output_tokens': 25},
          },
        ),
        AnthropicSseEvent(event: 'message_stop', data: {'type': 'message_stop'}),
      ]);

      final message = await AnthropicSseAssembler.collect(events);
      expect(message['id'], 'msg_1');
      expect(message['stop_reason'], 'tool_use');
      expect(message['usage'], {'input_tokens': 10, 'output_tokens': 25});
      final content = message['content'] as List;
      expect(content, hasLength(2));
      expect((content[0] as Map)['text'], 'Hello world!');
      expect((content[1] as Map)['input'], {'path': 'a.txt'});
    });
  });
}
