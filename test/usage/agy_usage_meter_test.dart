import 'package:baocode/usage/agy_usage_meter.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late List<UsageCall> kept;
  late AgyUsageMeter meter;

  setUp(() {
    now = DateTime(2026, 11, 24, 10);
    kept = [];
    meter = AgyUsageMeter(
      record: (call, {trace}) => kept.add(call),
      session: () => 's1',
      provider: 'provider-3',
      providerName: 'Antigravity',
      effort: 'high',
      clock: () => now,
    );
  });

  test('a turn: one call, timed, its tokens as agy told them', () {
    meter.receive({
      'type': 'system',
      'subtype': 'init',
      'model': 'gemini-3.8-flash',
    });
    meter.requested();
    now = now.add(const Duration(seconds: 2));
    meter.receive({
      'type': 'stream_event',
      'event': {'type': 'content_block_delta'},
    });
    now = now.add(const Duration(seconds: 8));
    meter.receive({
      'type': 'result',
      'is_error': false,
      'usage': {
        'input_tokens': 10854,
        'output_tokens': 300,
        'cache_read_input_tokens': 8794,
        'cache_creation_input_tokens': 0,
        'reasoning_tokens': 237,
      },
      'modelUsage': {
        'gemini-3.8-flash': {'contextWindow': 1048576},
      },
    });
    final call = kept.single;
    expect(call.provider, 'provider-3');
    expect(call.protocol, 'agy');
    expect(call.model, 'gemini-3.8-flash');
    expect(call.effort, 'high');
    expect(call.session, 's1');
    expect(call.firstToken, const Duration(seconds: 2));
    expect(call.duration, const Duration(seconds: 10));
    expect(
      (call.input, call.output, call.cacheRead, call.reasoning),
      (10854, 300, 8794, 237),
    );
  });

  test('failed: kept as failed, with no tokens', () {
    meter.requested();
    meter.receive({
      'type': 'result',
      'is_error': true,
      'result': 'quota exhausted',
      'usage': {'input_tokens': 9000, 'output_tokens': 0},
    });
    final call = kept.single;
    expect(call.status, 0);
    expect(call.error, 'quota exhausted');
    expect(call.input, 0);
  });

  test('stopped before agy said what it took: nothing kept', () {
    meter.requested();
    meter.receive({
      'type': 'result',
      'is_error': false,
      'usage': {'input_tokens': 0, 'output_tokens': 0},
    });
    expect(kept, isEmpty);
  });

  test(
    'records swarm and subagent usage steps and deduplicates by conv+step',
    () {
      meter.receive({
        'type': 'system',
        'subtype': 'agy_subagent_usage',
        'source': 'swarm',
        'conv_id': 'worker-conv-1',
        'agent_id': 'swarm-worker:backend',
        'agent_type': 'backend',
        'task': 'Implement API endpoint',
        'step_index': 1,
        'at': '2026-11-24T02:00:05Z',
        'model': 'gemini-4-carbon-medium',
        'input_tokens': 2089,
        'cache_read_tokens': 35640,
        'cache_write_tokens': 0,
        'output_tokens': 129,
        'reasoning_tokens': 40,
      });
      // Duplicate step from the same worker conversation is ignored.
      meter.receive({
        'type': 'system',
        'subtype': 'agy_subagent_usage',
        'source': 'swarm',
        'conv_id': 'worker-conv-1',
        'agent_id': 'swarm-worker:backend',
        'agent_type': 'backend',
        'step_index': 1,
        'at': '2026-11-24T02:00:05Z',
        'model': 'gemini-4-carbon-medium',
        'input_tokens': 2089,
        'cache_read_tokens': 35640,
        'output_tokens': 129,
      });
      // Zero-token step is skipped.
      meter.receive({
        'type': 'system',
        'subtype': 'agy_subagent_usage',
        'source': 'subagent',
        'conv_id': 'sub-conv-2',
        'agent_id': 'toolu_sub_2',
        'agent_type': 'research',
        'step_index': 1,
        'model': 'claude-sonnet-5-5-medium',
        'input_tokens': 0,
        'cache_read_tokens': 0,
        'output_tokens': 0,
      });
      // Distinct step on a different subagent is kept.
      meter.receive({
        'type': 'system',
        'subtype': 'agy_subagent_usage',
        'source': 'subagent',
        'conv_id': 'sub-conv-2',
        'agent_id': 'toolu_sub_2',
        'agent_type': 'research',
        'task': 'Inspect logs',
        'step_index': 2,
        'at': '2026-11-24T02:01:10Z',
        'model': 'claude-sonnet-5-5-medium',
        'input_tokens': 1200,
        'cache_read_tokens': 8000,
        'output_tokens': 300,
      });

      expect(kept, hasLength(2));
      final swarmCall = kept[0];
      expect(swarmCall.provider, 'provider-3');
      expect(swarmCall.protocol, 'agy');
      expect(swarmCall.session, 's1');
      expect(swarmCall.requestClass, UsageClass.subagent);
      expect(swarmCall.agentId, 'swarm-worker:backend');
      expect(swarmCall.agentType, 'backend');
      expect(swarmCall.task, 'Implement API endpoint');
      expect(swarmCall.model, 'gemini-4-carbon-medium');
      expect(swarmCall.at, DateTime.parse('2026-11-24T02:00:05Z').toLocal());
      expect(
        (
          swarmCall.input,
          swarmCall.cacheRead,
          swarmCall.cacheWrite,
          swarmCall.output,
          swarmCall.reasoning,
        ),
        (2089, 35640, 0, 129, 40),
      );
      expect(swarmCall.total, 2089 + 35640 + 129);

      final subCall = kept[1];
      expect(subCall.requestClass, UsageClass.subagent);
      expect(subCall.agentId, 'toolu_sub_2');
      expect(subCall.agentType, 'research');
      expect(subCall.task, 'Inspect logs');
      expect(subCall.model, 'claude-sonnet-5-5-medium');
      expect(
        (subCall.input, subCall.cacheRead, subCall.output),
        (1200, 8000, 300),
      );
    },
  );

  group('plugin mode', () {
    late AgyUsageMeter pluginMeter;

    setUp(() {
      pluginMeter = AgyUsageMeter(
        record: (call, {trace}) => kept.add(call),
        session: () => 'ps1',
        provider: 'codex',
        providerName: 'Codex',
        protocol: 'plugin',
        initialModel: 'gpt-5.4',
        fallbackModel: 'codex',
        recordEmptyFailures: false,
        effort: 'medium',
        clock: () => now,
      );
    });

    test(
      'normalizes model ids, updates effort on init, ignores assistant usage',
      () {
        pluginMeter.receive({
          'type': 'system',
          'subtype': 'init',
          'model': '@plugin:codex/claude-sonnet-4-6-20250514[1m]',
          'effort': 'high',
        });
        pluginMeter.requested();
        // Assistant message usage must be ignored so nothing is double-counted.
        pluginMeter.receive({
          'type': 'assistant',
          'message': {
            'id': 'm1',
            'usage': {'input_tokens': 999, 'output_tokens': 999},
          },
        });
        now = now.add(const Duration(milliseconds: 250));
        pluginMeter.receive({
          'type': 'stream_event',
          'event': {'type': 'content_block_delta'},
        });
        now = now.add(const Duration(milliseconds: 750));
        pluginMeter.receive({
          'type': 'result',
          'subtype': 'success',
          'is_error': false,
          'usage': {
            'input_tokens': 100,
            'output_tokens': 40,
            'cache_read_input_tokens': 250,
            'cache_creation_input_tokens': 10,
            'reasoning_tokens': 15,
          },
          'modelUsage': {
            '@plugin:codex/claude-sonnet-4-6-20250514': {
              'contextWindow': 200000,
            },
          },
          'turn_cost_usd': 0.015,
          'total_cost_usd': 0.015,
        });

        final call = kept.single;
        expect(call.provider, 'codex');
        expect(call.providerName, 'Codex');
        expect(call.protocol, 'plugin');
        expect(call.model, 'claude-sonnet-4-6');
        expect(call.effort, 'high');
        expect(call.firstToken, const Duration(milliseconds: 250));
        expect(call.duration, const Duration(seconds: 1));
        expect(call.input, 100);
        expect(call.output, 40);
        expect(call.cacheRead, 250);
        expect(call.cacheWrite, 10);
        expect(call.reasoning, 15);
        expect(call.costUsd, 0.015);
      },
    );

    test('falls back to provider id when model is default or null', () {
      pluginMeter.receive({
        'type': 'system',
        'subtype': 'init',
        'model': 'default',
      });
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'duration_ms': 320,
        'usage': {
          'input_tokens': 0,
          'output_tokens': 0,
          'cache_read_input_tokens': 500,
        },
        'modelUsage': {'default': const <String, Object?>{}},
      });
      final call = kept.single;
      expect(call.model, 'codex');
      expect(call.cacheRead, 500);
      expect(call.duration, const Duration(milliseconds: 320));
      expect(call.costUsd, isNull);
    });

    test('skips 0-usage failed/cancelled turns, keeps non-empty cancelled or cost-only turns', () {
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': true,
        'result': 'CLI failed',
        'usage': {'input_tokens': 0, 'output_tokens': 0},
      });
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': false,
        'usage': {'input_tokens': 0, 'output_tokens': 0},
      });
      expect(kept, isEmpty);

      // Cancelled turn that still reported partial usage is recorded as 499.
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'error_during_execution',
        'is_error': false,
        'usage': {'input_tokens': 50, 'output_tokens': 10},
      });
      expect(kept.last.status, UsageCall.cancelledStatus);
      expect(kept.last.cancelled, isTrue);
      expect(kept.last.total, 60);

      // Cost-only turn with 0 tokens is recorded.
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'is_error': false,
        'usage': {'input_tokens': 0, 'output_tokens': 0},
        'turn_cost_usd': 0.04,
        'total_cost_usd': 0.04,
      });
      expect(kept.last.status, 200);
      expect(kept.last.total, 0);
      expect(kept.last.costUsd, 0.04);
    });

    test('handles turn_cost_usd, total_cost_usd delta, resumed baseline, and stale totals', () {
      // Turn 1 on resumed session: cumulative 1.02, this turn 0.02.
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 10, 'output_tokens': 5},
        'total_cost_usd': 1.02,
        'turn_cost_usd': 0.02,
      });
      // Turn 2 with only cumulative total_cost_usd -> delta 0.03.
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 20, 'output_tokens': 5},
        'total_cost_usd': 1.05,
      });
      // Turn 3 with unchanged stale total_cost_usd -> null (not double-counted).
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 30, 'output_tokens': 5},
        'total_cost_usd': 1.05,
      });
      expect(kept.map((c) => c.costUsd).toList(), [
        closeTo(0.02, 1e-12),
        closeTo(0.03, 1e-12),
        isNull,
      ]);
    });

    test('preserves total_tokens-only payload as unclassifiedTokens without mis-attributing as input', () {
      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 0, 'output_tokens': 0, 'total_tokens': 1234},
      });
      expect(kept, hasLength(1));
      expect(kept.single.input, 0);
      expect(kept.single.output, 0);
      expect(kept.single.unclassifiedTokens, 1234);
      expect(kept.single.total, 1234);
      expect(kept.single.costUsd, isNull);

      pluginMeter.requested();
      pluginMeter.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 0, 'output_tokens': 0, 'total_tokens': 1234},
        'turn_cost_usd': 0.02,
        'total_cost_usd': 0.02,
      });
      expect(kept, hasLength(2));
      expect(kept.last.input, 0);
      expect(kept.last.output, 0);
      expect(kept.last.unclassifiedTokens, 1234);
      expect(kept.last.total, 1234);
      expect(kept.last.costUsd, 0.02);
    });

    test('resumed session treats first total_cost_usd as baseline instead of turn delta', () {
      final resumed = AgyUsageMeter(
        record: (call, {trace}) => kept.add(call),
        session: () => 'ps-resumed',
        provider: 'codex',
        providerName: 'Codex',
        protocol: 'plugin',
        recordEmptyFailures: false,
        resumedSession: true,
        clock: () => now,
      );
      resumed.requested();
      resumed.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 100, 'output_tokens': 20},
        'total_cost_usd': 5.00,
      });
      resumed.requested();
      resumed.receive({
        'type': 'result',
        'subtype': 'success',
        'usage': {'input_tokens': 120, 'output_tokens': 30},
        'total_cost_usd': 5.15,
      });
      expect(kept, hasLength(2));
      expect(kept[0].costUsd, isNull);
      expect(kept[1].costUsd, closeTo(0.15, 1e-12));
    });

    test('records reasoning-only agy_subagent_usage step', () {
      meter.receive({
        'type': 'system',
        'subtype': 'agy_subagent_usage',
        'conv_id': 'sub-reason-1',
        'agent_id': 'toolu_reason_1',
        'step_index': 7,
        'model': 'gemini-4-neon',
        'input_tokens': 0,
        'output_tokens': 0,
        'cache_read_tokens': 0,
        'cache_write_tokens': 0,
        'reasoning_tokens': 321,
      });
      expect(kept, hasLength(1));
      expect(kept.single.reasoning, 321);
      expect(kept.single.requestClass, UsageClass.subagent);
    });
  });
}
