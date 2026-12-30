import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show ForeignBrief, SessionStore;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/model_providers.dart' show ModelProviders;
import 'package:baocode/usage/usage_ledger.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_query.dart';
import 'package:baocode/usage/usage_tools.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _StubTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void emit(Map<String, Object?> message) {
    if (!_out.isClosed) _out.add(message);
  }

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final req = message['request'] as Map;
    final subtype = req['subtype'];
    if (subtype == 'get_context_usage') {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': message['request_id'],
          'error': 'unavailable',
        },
      });
      return;
    }
    final payload = subtype == 'initialize'
        ? const <String, Object?>{
            'commands': <Object?>[],
            'models': [
              {'value': 'sonnet', 'displayName': 'Sonnet', 'description': ''},
            ],
            'current_permission_mode': 'default',
          }
        : const <String, Object?>{};
    _out.add({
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
  Future<void> get exited => _out.done;
}

class _FakePluginManager extends KernelPluginManager {
  _FakePluginManager(this.installed, this._models);

  @override
  final List<InstalledPluginRecord> installed;
  final Map<String, List<KernelOption>> _models;

  @override
  List<CatalogEntry> get catalog => const [];
  @override
  List<KernelOption> cachedModelsOf(String pluginId, {String? host}) =>
      _models[pluginId] ?? const [];
  @override
  Map<String, List<KernelOption>> cachedEffortsOf(
    String pluginId, {
    String? host,
  }) => const {};
  @override
  Map<String, PluginCliProbe> get cliProbes => const {};
  @override
  bool get initialized => true;
  @override
  BunRuntime get bun => BunRuntime.instance;
  @override
  Future<void> initialize() async {}
  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}
  @override
  Future<void> setEnabled(String id, bool enabled) async {}
  @override
  Future<void> reload(String id) async {}
  @override
  Map<String, Object?> configOf(String id) => const {};
  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};
  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}
  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      const PluginHealthCheck(status: KernelHealthStatus.ready);
  @override
  Future<void> probeClis() async {}
  @override
  Future<String> readLogs(String id) async => '';
  @override
  String? installDirOf(String id) => null;
  @override
  Future<void> disposeAll() async {}
}

class _FakeEventsKernel with KernelEventSource implements AgentKernel {
  _FakeEventsKernel(this.onSend);

  final void Function(_FakeEventsKernel kernel, KernelTurn turn) onSend;

  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'codex',
    label: 'Codex',
    icon: Icons.hub_outlined,
    description: 'Codex',
    create: (_) => this,
  );
  @override
  KernelHealth get health => KernelHealth.ready;
  @override
  String? get sessionId => 'remote-1';
  @override
  void prepare() {}
  @override
  void send(KernelTurn turn) => onSend(this, turn);
  @override
  void cancel() {}
  @override
  void answer(String requestId, InteractionAnswer answer) {}
  @override
  void restart() {}
  @override
  void release({bool force = false}) {}
  @override
  Future<void> get stopped => Future.value();
  @override
  void dispose() => closeEvents();

  void push(KernelEvent event) => emit(event);
}

InstalledPluginRecord _pluginRecord(
  String id,
  String label, {
  String protocolMode = KernelPluginManifest.defaultProtocolMode,
}) => InstalledPluginRecord(
  id: id,
  name: id,
  version: '1.0.0',
  source: 'bundled:$id',
  enabled: true,
  installedAt: DateTime.utc(2026),
  manifest: KernelPluginManifest(
    id: id,
    name: id,
    version: '1.0.0',
    label: label,
    description: '$label plugin',
    entry: 'index.ts',
    protocolMode: protocolMode,
    capabilities: const {KernelCapability.model, KernelCapability.effort},
    platforms: const [],
    configSchema: const [],
    hasRuntimeDependencies: false,
  ),
);

void main() {
  late UsageLedger ledger;
  late UsageLedger prevLedger;
  late UsagePrices prevPrices;
  late KernelPluginManager? prevManager;
  late _FakePluginManager manager;
  late DateTime now;

  setUp(() {
    now = DateTime(2026, 12, 17, 12);
    prevLedger = UsageLedger.current;
    prevPrices = UsagePrices.current;
    prevManager = KernelPluginManager.current;
    ledger = UsageLedger(MemoryUsageStorage(), clock: () => now);
    UsageLedger.current = ledger;
    UsagePrices.current = UsagePrices({
      'codex/gpt-5.4': const ModelPrice(input: 2, output: 8),
      'gemini/gemini-2.5-pro': const ModelPrice(input: 1.25, output: 10),
    });
    manager = _FakePluginManager(
      [
        _pluginRecord('gemini', 'Gemini CLI'),
        _pluginRecord('codex', 'Codex'),
        _pluginRecord(
          'antigravity',
          'Antigravity',
          protocolMode: KernelPluginManifest.claudeStreamProtocolMode,
        ),
      ],
      const {
        'gemini': [
          KernelOption(
            'gemini-2.5-pro',
            'Gemini 2.5 Pro',
            Icons.hub_outlined,
            '',
          ),
        ],
        'codex': [KernelOption('gpt-5.4', 'GPT-5.4', Icons.hub_outlined, '')],
        'antigravity': [
          KernelOption('gemini-3.8-flash', 'Flash', Icons.hub_outlined, ''),
        ],
      },
    );
    KernelPluginManager.current = manager;
  });

  tearDown(() {
    UsageLedger.current = prevLedger;
    UsagePrices.current = prevPrices;
    KernelPluginManager.current = prevManager;
    ledger.dispose();
    manager.dispose();
  });

  test('events-mode plugin records exact single call per turn, deltas, cost, and skips empty errors', () async {
    late _StubTransport transport;
    final kernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(
        cwd: '/tmp/proj',
        settings: {'model': '@plugin:gemini/gemini-2.5-pro'},
      ),
      providers: ModelProviders.memory(),
      start: (_) async => transport = _StubTransport(),
    );
    addTearDown(kernel.dispose);
    final events = <KernelEvent>[];
    final sub = kernel.events.listen(events.add);
    addTearDown(sub.cancel);

    // Turn 1: explicit costUsd on resumed session + cache + thought tokens.
    kernel.send(const KernelTurn(id: 'u1', text: 'hello'));
    await pumpEventQueue();
    transport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-gem',
      'model': 'gemini-2.5-pro',
      'effort': 'high',
    });
    transport.emit({
      'type': 'stream_event',
      'event': {
        'type': 'message_start',
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'model': 'gemini-2.5-pro',
          'usage': {'input_tokens': 0, 'output_tokens': 0},
        },
      },
    });
    transport.emit({
      'type': 'stream_event',
      'event': {
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'hi'},
      },
    });
    // Zero-usage assistant message must not cause a second record.
    transport.emit({
      'type': 'assistant',
      'kernelId': 'gemini',
      'message': {
        'id': 'm1',
        'role': 'assistant',
        'model': 'gemini-2.5-pro',
        'content': const [
          {'type': 'text', 'text': 'hi'},
        ],
        'usage': const {'input_tokens': 0, 'output_tokens': 0},
      },
    });
    transport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 420,
      'total_cost_usd': 1.02,
      'turn_cost_usd': 0.02,
      'usage': {
        'input_tokens': 1000,
        'output_tokens': 200,
        'cache_read_input_tokens': 4000,
        'cache_creation_input_tokens': 500,
        'reasoning_tokens': 80,
      },
      'modelUsage': {
        'gemini-2.5-pro': {'contextWindow': 1000000},
      },
    });
    await pumpEventQueue();

    // Turn 2: no explicit cost -> falls back to UsagePrices.
    kernel.send(const KernelTurn(id: 'u2', text: 'again'));
    await pumpEventQueue();
    transport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-gem',
      'model': 'gemini-2.5-pro',
    });
    transport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 180,
      'usage': {
        'input_tokens': 1000000,
        'output_tokens': 0,
        'cache_read_input_tokens': 0,
        'cache_creation_input_tokens': 0,
        'reasoning_tokens': 0,
      },
      'modelUsage': {'gemini-2.5-pro': const <String, Object?>{}},
    });
    await pumpEventQueue();

    // Turn 3: 0-usage error turn -> skipped.
    kernel.send(const KernelTurn(id: 'u3', text: 'boom'));
    await pumpEventQueue();
    transport.emit({
      'type': 'result',
      'subtype': 'error_during_execution',
      'is_error': true,
      'result': 'network failure',
      'usage': const {'input_tokens': 0, 'output_tokens': 0},
    });
    await pumpEventQueue();

    // Turn 4: 0-usage cancelled turn -> skipped.
    kernel.send(const KernelTurn(id: 'u4', text: 'stop'));
    await pumpEventQueue();
    transport.emit({
      'type': 'result',
      'subtype': 'error_during_execution',
      'is_error': false,
      'usage': const {'input_tokens': 0, 'output_tokens': 0},
    });
    await pumpEventQueue();

    final calls = await ledger.ofSession('sess-gem');
    expect(calls, hasLength(2));

    expect(calls[0].provider, 'gemini');
    expect(calls[0].providerName, 'Gemini CLI');
    expect(calls[0].protocol, 'plugin');
    expect(calls[0].model, 'gemini-2.5-pro');
    expect(calls[0].effort, 'high');
    expect(calls[0].input, 1000);
    expect(calls[0].output, 200);
    expect(calls[0].cacheRead, 4000);
    expect(calls[0].cacheWrite, 500);
    expect(calls[0].reasoning, 80);
    expect(calls[0].prompt, 5500);
    expect(calls[0].total, 5700);
    expect(calls[0].costUsd, 0.02);

    expect(calls[1].input, 1000000);
    expect(calls[1].costUsd, isNull);

    // TurnEnded for turn 1 receives per-turn delta cost (0.02), not cumulative 1.02.
    final ended1 = events.whereType<TurnEnded>().firstWhere(
      (e) => e.turnId == 'u1',
    );
    expect(ended1.usage?.totalTokens, 5700);
    expect(ended1.usage?.costUsd, closeTo(0.02, 1e-12));

    // Session stats retain cumulative 1.02.
    final lastStats = events.whereType<StatsReported>().last;
    expect(lastStats.stats.costUsd, closeTo(1.02, 1e-12));

    // Summary & reportOf aggregate explicit cost (0.02) + table fallback (1.25).
    final summary = UsageSummary.of(calls, const UsageFilter());
    expect(summary.totals.cost.byCurrency['USD'], closeTo(1.27, 1e-9));
    expect(summary.byProvider['gemini']!.label, 'Gemini CLI');

    final report = await UsageTools.reportOf(
      const {'session': 'sess-gem'},
      current: 'sess-gem',
      ledger: ledger,
      prices: UsagePrices.current,
      now: now,
    );
    expect((report['totals']! as Map)['calls'], 2);
    expect(
      ((report['totals']! as Map)['cost']! as Map)['USD'],
      closeTo(1.27, 1e-9),
    );
  });

  test('preserves Antigravity claude-stream, Claude Code, and skips custom proxy provider', () async {
    // 1. Antigravity: protocol 'agy', keeps failed turn as status 0.
    late _StubTransport agyTransport;
    final agyKernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(
        cwd: '/tmp/proj',
        settings: {'model': '@plugin:antigravity/gemini-3.8-flash'},
      ),
      providers: ModelProviders.memory(),
      start: (_) async => agyTransport = _StubTransport(),
    );
    addTearDown(agyKernel.dispose);
    agyKernel.send(const KernelTurn(id: 'a1', text: 'fail'));
    await pumpEventQueue();
    agyTransport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-agy',
      'model': 'gemini-3.8-flash',
    });
    agyTransport.emit({
      'type': 'result',
      'subtype': 'error_during_execution',
      'is_error': true,
      'result': 'quota',
      'usage': const {'input_tokens': 500, 'output_tokens': 0},
    });
    await pumpEventQueue();
    final agyCalls = await ledger.ofSession('sess-agy');
    expect(agyCalls, hasLength(1));
    expect(agyCalls.single.protocol, 'agy');
    expect(agyCalls.single.status, 0);
    expect(agyCalls.single.input, 0);

    // 2. Claude Code built-in: records via ClaudeUsageMeter with 'claude-code'.
    late _StubTransport ccTransport;
    final ccKernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(cwd: '/tmp/proj', settings: {'model': 'sonnet'}),
      providers: ModelProviders.memory(),
      start: (_) async => ccTransport = _StubTransport(),
    );
    addTearDown(ccKernel.dispose);
    ccKernel.send(const KernelTurn(id: 'c1', text: 'hi'));
    await pumpEventQueue();
    ccTransport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-cc',
      'model': 'claude-sonnet-4-6',
    });
    ccTransport.emit({
      'type': 'stream_event',
      'event': {
        'type': 'message_start',
        'message': {
          'id': 'msg_cc_1',
          'role': 'assistant',
          'model': 'claude-sonnet-4-6',
          'usage': {'input_tokens': 100, 'output_tokens': 1},
        },
      },
    });
    ccTransport.emit({
      'type': 'stream_event',
      'event': {
        'type': 'message_delta',
        'delta': {'stop_reason': 'end_turn'},
        'usage': {'output_tokens': 20},
      },
    });
    ccTransport.emit({
      'type': 'stream_event',
      'event': {'type': 'message_stop'},
    });
    ccTransport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
    });
    await pumpEventQueue();
    final ccCalls = await ledger.ofSession('sess-cc');
    expect(ccCalls, hasLength(1));
    expect(ccCalls.single.provider, 'claude-code');
    expect(ccCalls.single.protocol, 'anthropic');

    // 3. Custom proxy provider: NO-OP meter (proxy records its calls already).
    const gateway = ModelProvider(
      id: 'gw',
      name: 'Gateway',
      baseUrl: 'https://gw.example/v1',
      models: [ProviderModel(id: 'glm-5')],
    );
    late _StubTransport gwTransport;
    final gwKernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(cwd: '/tmp/proj', settings: {'model': '@gw/glm-5'}),
      providers: ModelProviders.memory(providers: const [gateway]),
      providerEnvironment: (provider, model) async => {
        'ANTHROPIC_BASE_URL': 'http://127.0.0.1:9999/${provider.id}',
      },
      start: (_) async => gwTransport = _StubTransport(),
    );
    addTearDown(gwKernel.dispose);
    gwKernel.send(const KernelTurn(id: 'g1', text: 'hi'));
    await pumpEventQueue();
    gwTransport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-gw',
      'model': 'glm-5',
    });
    gwTransport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'usage': const {'input_tokens': 200, 'output_tokens': 50},
      'total_cost_usd': 0.05,
    });
    await pumpEventQueue();
    expect(await ledger.ofSession('sess-gw'), isEmpty);
  });

  test('TurnUsage.merge preserves extended fields and totalTokens', () {
    const a = TurnUsage(
      inputTokens: 10,
      outputTokens: 5,
      cacheReadTokens: 20,
      cacheCreationTokens: 2,
      reasoningTokens: 3,
      costUsd: 0.01,
      model: 'gpt-5.4',
    );
    const b = TurnUsage(
      inputTokens: 4,
      outputTokens: 6,
      cacheReadTokens: 10,
      reasoningTokens: 2,
      tokensPerSecond: 30,
      costUsd: 0.02,
      model: 'gpt-5.4-mini',
    );
    final merged = TurnUsage.merge(a, b)!;
    expect(merged.inputTokens, 14);
    expect(merged.outputTokens, 11);
    expect(merged.cacheReadTokens, 30);
    expect(merged.cacheCreationTokens, 2);
    expect(merged.reasoningTokens, 5);
    expect(merged.totalTokens, 57);
    expect(merged.tokensPerSecond, 30);
    expect(merged.costUsd, closeTo(0.03, 1e-12));
    expect(merged.model, 'gpt-5.4-mini');
    expect(const TurnUsage(costUsd: 0.1).totalTokens, isNull);
    expect(const TurnUsage(totalTokens: 77).totalTokens, 77);
  });

  test('end-to-end PluginEventCodec -> PluginClaudeTransport -> ClaudeCodeKernel -> UsageLedger', () async {
    final tmp = await Directory.systemTemp.createTemp('plugin_usage_e2e_');
    addTearDown(() => tmp.delete(recursive: true));
    var turnCount = 0;

    final kernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      KernelContext(
        cwd: tmp.path,
        settings: const {'model': '@plugin:codex/default'},
      ),
      providers: ModelProviders.memory(),
      start: (launch) => PluginClaudeTransport.start(
        launch,
        pluginId: 'codex',
        label: 'Codex',
        store: SessionStore(sessionId: 'sess-e2e', cwd: tmp.path),
        brief: const ForeignBrief(),
        createKernel: (_) => _FakeEventsKernel((k, turn) {
          turnCount++;
          k.push(TurnStarted(k.nextSeq, turn.id));
          if (turnCount == 1) {
            // Resumed cumulative session cost = 1.05, this turn = 0.05.
            k.push(
              PluginEventCodec.decodeEvent({
                'type': 'usage',
                'usage': {'size': 200000, 'used': 3000},
              }, k.nextSeq)!,
            );
            k.push(
              PluginEventCodec.decodeEvent({
                'type': 'stats',
                'stats': {'costUsd': 1.05},
              }, k.nextSeq)!,
            );
            k.push(
              ItemUpserted(
                k.nextSeq,
                'a1',
                const AssistantTextItem(''),
                streaming: true,
              ),
            );
            k.push(TextDelta(k.nextSeq, 'a1', 0, 'ok'));
            k.push(
              ItemCompleted(
                k.nextSeq,
                'a1',
                item: const AssistantTextItem('ok'),
              ),
            );
            k.push(
              PluginEventCodec.decodeEvent({
                'type': 'turnEnded',
                'turnId': turn.id,
                'workedMs': 350,
                'usage': {
                  'inputTokens': 200,
                  'outputTokens': 50,
                  'cacheReadTokens': 800,
                  'cacheCreationTokens': 100,
                  'reasoningTokens': 20,
                  'costUsd': 0.05,
                  'model': 'gpt-5.4',
                },
              }, k.nextSeq)!,
            );
          } else {
            // Second turn: stats-only delta (+0.03), no explicit TurnUsage.costUsd.
            k.push(
              PluginEventCodec.decodeEvent({
                'type': 'stats',
                'stats': {
                  'cost': {'amount': 1.08, 'currency': 'USD'},
                },
              }, k.nextSeq)!,
            );
            k.push(
              PluginEventCodec.decodeEvent({
                'type': 'turnEnded',
                'turnId': turn.id,
                'workedMs': 150,
                'usage': {
                  'inputTokens': 300,
                  'outputTokens': 75,
                  'model': 'gpt-5.4',
                },
              }, k.nextSeq)!,
            );
          }
        }),
      ),
    );
    addTearDown(kernel.dispose);
    final ended = <TurnEnded>[];
    final sub = kernel.events
        .where((e) => e is TurnEnded)
        .cast<TurnEnded>()
        .listen(ended.add);
    addTearDown(sub.cancel);

    kernel.send(const KernelTurn(id: 'e1', text: 'first'));
    await pumpEventQueue();
    kernel.send(const KernelTurn(id: 'e2', text: 'second'));
    await pumpEventQueue();

    final calls = await ledger.ofSession('sess-e2e');
    expect(calls, hasLength(2));
    expect(calls[0].provider, 'codex');
    expect(calls[0].providerName, 'Codex');
    expect(calls[0].protocol, 'plugin');
    expect(calls[0].model, 'gpt-5.4');
    expect(calls[0].input, 200);
    expect(calls[0].output, 50);
    expect(calls[0].cacheRead, 800);
    expect(calls[0].cacheWrite, 100);
    expect(calls[0].reasoning, 20);
    expect(calls[0].costUsd, closeTo(0.05, 1e-12));

    expect(calls[1].model, 'gpt-5.4');
    expect(calls[1].input, 300);
    expect(calls[1].output, 75);
    expect(calls[1].costUsd, closeTo(0.03, 1e-12));

    expect(ended.map((e) => e.usage?.costUsd).toList(), [
      closeTo(0.05, 1e-12),
      closeTo(0.03, 1e-12),
    ]);
  });

  test('preserves total_tokens-only plugin result as unclassifiedTokens in UsageLedger and forwards to TurnEnded', () async {
    late _StubTransport transport;
    final kernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(
        cwd: '/tmp/proj',
        settings: {'model': '@plugin:codex/gpt-5.4'},
      ),
      providers: ModelProviders.memory(),
      start: (_) async => transport = _StubTransport(),
    );
    addTearDown(kernel.dispose);
    final ended = <TurnEnded>[];
    final sub = kernel.events
        .where((e) => e is TurnEnded)
        .cast<TurnEnded>()
        .listen(ended.add);
    addTearDown(sub.cancel);

    // Turn 1: total_tokens only, no cost -> kept as unclassifiedTokens in ledger.
    kernel.send(const KernelTurn(id: 't1', text: 'hi'));
    await pumpEventQueue();
    transport.emit({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'sess-tot',
      'model': 'gpt-5.4',
    });
    transport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 200,
      'usage': const {
        'input_tokens': 0,
        'output_tokens': 0,
        'cache_read_input_tokens': 0,
        'cache_creation_input_tokens': 0,
        'reasoning_tokens': 0,
        'total_tokens': 1234,
      },
    });
    await pumpEventQueue();

    // Turn 2: total_tokens + positive cost -> kept as unclassifiedTokens with cost in ledger.
    kernel.send(const KernelTurn(id: 't2', text: 'hi 2'));
    await pumpEventQueue();
    transport.emit({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 150,
      'turn_cost_usd': 0.02,
      'total_cost_usd': 0.02,
      'usage': const {
        'input_tokens': 0,
        'output_tokens': 0,
        'total_tokens': 2500,
      },
    });
    await pumpEventQueue();

    expect(ended, hasLength(2));
    expect(ended[0].usage?.totalTokens, 1234);
    expect(ended[0].usage?.inputTokens, isNull);
    expect(ended[0].usage?.outputTokens, isNull);
    expect(ended[1].usage?.totalTokens, 2500);
    expect(ended[1].usage?.inputTokens, isNull);
    expect(ended[1].usage?.outputTokens, isNull);
    expect(ended[1].usage?.costUsd, closeTo(0.02, 1e-12));

    final calls = await ledger.ofSession('sess-tot');
    expect(calls, hasLength(2));
    expect(calls[0].input, 0);
    expect(calls[0].output, 0);
    expect(calls[0].unclassifiedTokens, 1234);
    expect(calls[0].total, 1234);
    expect(calls[0].costUsd, isNull);
    expect(calls[1].input, 0);
    expect(calls[1].output, 0);
    expect(calls[1].unclassifiedTokens, 2500);
    expect(calls[1].total, 2500);
    expect(calls[1].costUsd, closeTo(0.02, 1e-12));
  });
}
