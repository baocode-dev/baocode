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

  test('records swarm and subagent usage steps and deduplicates by conv+step', () {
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
    expect((subCall.input, subCall.cacheRead, subCall.output), (1200, 8000, 300));
  });
}
