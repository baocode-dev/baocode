import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/usage/claude_usage_meter.dart';
import 'package:baocode/usage/usage_prices.dart';
import 'package:baocode/usage/usage_quota.dart';
import 'package:baocode/usage/usage_record.dart';
import 'package:baocode/usage/usage_trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime(2026, 11, 1, 10);
  late DateTime now;
  late List<UsageCall> kept;
  late ClaudeUsageMeter meter;

  void at(int ms) => now = start.add(Duration(milliseconds: ms));
  Map<String, Object?> event(Map<String, Object?> event, [String? parent]) => {
    'type': 'stream_event',
    'event': event,
    'parent_tool_use_id': parent,
  };
  Map<String, Object?> assistant(
    String id,
    Map<String, Object?> usage, {
    String? parent,
    List<Map<String, Object?>> content = const [],
    String model = 'claude-opus-5-5',
  }) => {
    'type': 'assistant',
    'parent_tool_use_id': parent,
    'message': {'id': id, 'model': model, 'usage': usage, 'content': content},
  };

  setUp(() {
    at(0);
    kept = [];
    meter = ClaudeUsageMeter(
      record: (call, {trace}) => kept.add(call),
      session: () => 's1',
      providerName: 'Claude Max',
      quota: () => (
        utilization: {'five_hour': 0.25, 'seven_day': 0.4},
        resetsAt: {'five_hour': start.toUtc()},
      ),
      clock: () => now,
    );
  });

  test('a streamed call timed from its asking, its tokens, cache and '
      'calls as told', () {
    meter
      ..receive({'type': 'system', 'subtype': 'init', 'model': 'opus[1m]'})
      ..receive({
        'type': 'system',
        'subtype': 'status',
        'status': 'requesting',
      });
    at(1000);
    meter.receive(
      event({
        'type': 'message_start',
        'message': {
          'id': 'msg_1',
          'model': 'claude-opus-5-5[1m]',
          'usage': {
            'input_tokens': 10,
            'cache_read_input_tokens': 1000,
            'cache_creation_input_tokens': 200,
            'cache_creation': {'ephemeral_1h_input_tokens': 50},
            'output_tokens': 1,
          },
        },
      }),
    );
    // A block opened empty, its signature: not yet the answer.
    at(1200);
    meter
      ..receive(
        event({
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'thinking', 'thinking': ''},
        }),
      )
      ..receive(
        event({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'signature_delta', 'signature': 'sig'},
        }),
      );
    at(1500);
    meter.receive(
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'Reading'},
      }),
    );
    at(2000);
    final read = {'type': 'tool_use', 'id': 'toolu_1', 'name': 'Read'};
    meter
      ..receive(
        event({
          'type': 'content_block_start',
          'index': 1,
          'content_block': read,
        }),
      )
      // The whole message as the CLI tells it: its call counted once.
      ..receive(assistant('msg_1', {'output_tokens': 1}, content: [read]))
      ..receive(
        event({
          'type': 'message_delta',
          'delta': {'stop_reason': 'tool_use'},
          'usage': {'output_tokens': 300},
        }),
      );
    at(4000);
    meter.receive(event({'type': 'message_stop'}));
    // Told again after: not kept twice.
    meter.receive(assistant('msg_1', {'output_tokens': 300}));

    expect(kept, hasLength(1));
    final call = kept.single;
    expect(call.at, start);
    expect(call.headers, const Duration(seconds: 1));
    expect(call.firstToken, const Duration(milliseconds: 1500));
    expect(call.duration, const Duration(seconds: 4));
    expect(call.provider, 'claude-code');
    expect(call.providerName, 'Claude Max');
    expect(call.model, 'claude-opus-5-5');
    expect(call.session, 's1');
    expect(
      (call.input, call.cacheRead, call.cacheWrite, call.cacheWriteLong),
      (10, 1000, 200, 50),
    );
    expect(call.output, 300);
    expect(call.stopReason, 'tool_use');
    expect(call.toolCalls, {'Read': 1});
    expect(call.quota, {'five_hour': 0.25, 'seven_day': 0.4});
    expect(call.speed, closeTo(300 / 2.5, 1e-9));
    // Kept and read back as it was.
    final read2 = UsageCall.decode(call.encode())!;
    expect(read2.cacheWriteLong, 50);
    expect(read2.quotaResetsAt, {'five_hour': start.toUtc()});
    expect(call.brief.labeled().quotaResetsAt, read2.quotaResetsAt);
    expect(read2.quota, {'five_hour': 0.25, 'seven_day': 0.4});
  });

  test('the final streamed usage replaces placeholder input tokens', () {
    void stream(String id, int input, int read) {
      meter
        ..receive(
          event({
            'type': 'message_start',
            'message': {
              'id': id,
              'model': 'claude-opus-5-5',
              'usage': {'input_tokens': 44200, 'output_tokens': 0},
            },
          }),
        )
        ..receive(
          event({
            'type': 'message_delta',
            'usage': {
              'input_tokens': input,
              'cache_read_input_tokens': read,
              'cache_creation_input_tokens': 0,
              'output_tokens': 379,
            },
          }),
        )
        ..receive(event({'type': 'message_stop'}));
    }

    stream('msg_1', 2837, 74752);
    // An upstream whose message_delta gives 0 as a placeholder.
    stream('msg_zero', 0, 0);

    expect(kept, hasLength(2));
    final call = kept.first;
    expect((call.input, call.cacheRead, call.output), (2837, 74752, 379));
    expect(call.cacheRead / call.prompt, closeTo(74752 / (2837 + 74752), 1e-9));
    final zero = kept.last;
    expect((zero.input, zero.cacheRead), (44200, 0));
  });

  test("a subagent's calls, seen whole, counted as its kind's and task's, "
      'not timed; kept at the turn\'s end, the output its messages did not '
      'tell spread over them', () {
    meter.receive(
      assistant(
        'msg_main',
        {'input_tokens': 5, 'output_tokens': 40},
        content: [
          {
            'type': 'tool_use',
            'id': 'toolu_agent',
            'name': 'Agent',
            'input': {'subagent_type': 'Explore', 'description': 'Find it'},
          },
        ],
      ),
    );
    at(3000);
    for (final id in ['msg_sub1', 'msg_sub2']) {
      meter
        ..receive(
          assistant(
            id,
            {'input_tokens': 800, 'output_tokens': 1},
            parent: 'toolu_agent',
            model: 'claude-haiku-5-5',
          ),
        )
        // Its calls answered: the call is done.
        ..receive({'type': 'user', 'parent_tool_use_id': 'toolu_agent'});
    }
    expect(kept, isEmpty);
    // The CLI's totals: 41 more output than told, and no more input: the
    // calls seen whole (the main agent's here too) share it.
    meter.receive({
      'type': 'result',
      'modelUsage': {
        'claude-haiku-5-5': {'inputTokens': 1605, 'outputTokens': 83},
      },
    });
    expect(kept.map((c) => c.requestClass), [
      UsageClass.subagent,
      UsageClass.subagent,
      UsageClass.main,
    ]);
    final sub = kept.first;
    expect(sub.agentId, 'toolu_agent');
    expect(sub.agentType, 'Explore');
    expect(sub.task, 'Find it');
    expect(sub.firstToken, isNull);
    expect(sub.duration, Duration.zero);
    expect(kept.map((c) => c.output), [15, 15, 53]);
    expect(kept.fold(0, (sum, c) => sum + c.output), 83);
  });

  test("the CLI's totals past the calls seen kept as its own call, once; "
      'totals started over taken as they are', () {
    meter.receive(
      assistant('msg_1', {'input_tokens': 100, 'output_tokens': 10}),
    );
    Map<String, Object?> result(int haikuIn) => {
      'type': 'result',
      'modelUsage': {
        'claude-opus-5-5': {'inputTokens': 100, 'outputTokens': 10},
        'claude-haiku-5-5': {'inputTokens': haikuIn, 'outputTokens': 30},
      },
    };
    meter.receive(result(500));
    expect(kept, hasLength(2));
    final own = kept.last;
    expect(own.requestClass, UsageClass.auxiliary);
    expect(own.model, 'claude-haiku-5-5');
    expect((own.input, own.output), (500, 30));
    meter.receive(result(500));
    expect(kept, hasLength(2));
    // A /clear: the totals fell. Nothing kept for it, counted from there.
    meter.receive({
      'type': 'result',
      'modelUsage': {
        'claude-haiku-5-5': {'inputTokens': 20, 'outputTokens': 2},
      },
    });
    expect(kept, hasLength(2));
    meter.receive({
      'type': 'result',
      'modelUsage': {
        'claude-haiku-5-5': {'inputTokens': 70, 'outputTokens': 2},
      },
    });
    expect(kept.last.input, 50);
  });

  test('the main agent\'s request shown while under way: asked, then '
      'streaming; none once it is kept or the turn is over', () {
    final shown = <Object, UsageCall Function()>{};
    meter = ClaudeUsageMeter(
      record: (call, {trace}) => kept.add(call),
      session: () => 's1',
      underway: (key, progress) =>
          progress == null ? shown.remove(key) : shown[key] = progress,
      clock: () => now,
    );
    meter.receive({'type': 'system', 'subtype': 'init', 'model': 'opus'});
    expect(shown, isEmpty);
    meter.requested();
    at(2000);
    var progress = shown.values.single();
    expect(
      (progress.at, progress.duration),
      (start, const Duration(seconds: 2)),
    );
    expect(progress.status, 0);
    expect(progress.session, 's1');
    expect(progress.firstToken, isNull);
    meter.receive(
      event({
        'type': 'message_start',
        'message': {
          'id': 'msg_1',
          'model': 'claude-opus-5-5',
          'usage': {'input_tokens': 10, 'output_tokens': 1},
        },
      }),
    );
    at(3000);
    meter.receive(
      event({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'Hi'},
      }),
    );
    progress = shown.values.single();
    // The same call, from its asking.
    expect(progress.at, start);
    expect(progress.model, 'claude-opus-5-5');
    expect(progress.input, 10);
    expect(progress.firstToken, const Duration(seconds: 3));
    at(4000);
    meter.receive(
      event({
        'type': 'message_delta',
        'delta': {'stop_reason': 'tool_use'},
        'usage': {'output_tokens': 20},
      }),
    );
    meter.receive(event({'type': 'message_stop'}));
    expect(kept, hasLength(1));
    expect(shown, isEmpty);
    // Its tools' results: the next is asked, till the turn is over.
    meter.receive({'type': 'user', 'parent_tool_use_id': null});
    expect(shown, hasLength(1));
    meter.receive({'type': 'result', 'modelUsage': <String, Object?>{}});
    expect(shown, isEmpty);
  });

  test('a request tried again kept as failed', () {
    meter.receive({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-5',
    });
    meter.requested();
    at(2000);
    meter.receive({
      'type': 'system',
      'subtype': 'api_retry',
      'error_status': 529,
      'error': 'overloaded',
      'retry_delay_ms': 1000,
    });
    final failed = kept.single;
    expect(failed.failed, isTrue);
    expect(failed.status, 529);
    expect(failed.duration, const Duration(seconds: 2));
  });

  test("Claude Code's own models priced at Anthropic's where not set", () {
    final prices = UsagePrices();
    final opus = prices.of('claude-code', 'claude-opus-5-5')!;
    expect((opus.input, opus.output, opus.cacheRead), (4, 20, 0.2));
    expect(prices.of('relay', 'claude-opus-5-5'), isNull);
    expect(ClaudePrices.of('claude-sonnet-5-5-20260901')?.input, 2);
    UsageCall call({
      int input = 0,
      int write = 0,
      int long = 0,
      bool fast = false,
      String model = 'claude-opus-5-5',
    }) => UsageCall(
      at: start,
      duration: Duration.zero,
      status: 200,
      provider: 'claude-code',
      model: model,
      input: input,
      cacheWrite: write,
      cacheWriteLong: long,
      fast: fast,
    );
    // A million written, a quarter of it kept an hour: 0.75 × 5 + 0.25 × 8.
    expect(opus.cost(call(write: 1000000, long: 250000)), closeTo(5.75, 1e-9));
    expect(opus.cost(call(input: 1000000, fast: true)), closeTo(8, 1e-9));
    final haiku = prices.of('claude-code', 'claude-haiku-5-5')!;
    expect(haiku.cost(call(input: 100000)), closeTo(0.01, 1e-9));
    // Past 100K, all of it at the long prompts' price.
    expect(haiku.cost(call(input: 200000)), closeTo(0.1, 1e-9));
    // The user's own price first.
    final own = UsagePrices({
      'claude-code/claude-opus-5-5': const ModelPrice(input: 1, output: 1),
    });
    expect(own.of('claude-code', 'claude-opus-5-5')?.input, 1);
  });

  test("a plan's limits over the calls: what each rise took, a fall its "
      'starting over, what 1% of the week came to', () {
    UsageCall call(int hour, double five, double week) => UsageCall(
      at: start.add(Duration(hours: hour)),
      duration: Duration.zero,
      status: 200,
      provider: 'claude-code',
      model: 'claude-sonnet-5-5',
      input: 1000000,
      quota: {'seven_day': week, 'five_hour': five},
    );
    final quota = UsageQuota.of([
      call(0, 0.2, 0.1),
      call(1, 0.5, 0.12),
      call(6, 0.1, 0.13),
    ], prices: UsagePrices());
    expect(quota.windows.map((w) => w.type), ['five_hour', 'seven_day']);
    final five = quota.windows.first;
    expect((five.now, five.peak, five.resets), (0.1, 0.5, 1));
    expect(five.used, closeTo(0.3, 1e-9));
    final week = quota.windows.last;
    expect(week.used, closeTo(0.03, 1e-9));
    // The 2M tokens after the first reading took 3% of the week.
    expect(quota.tokensPerPercent, closeTo(2000000 / 3, 1e-6));
    expect(quota.costPerPercent!.byCurrency['USD'], closeTo(4 / 3, 1e-9));
    expect(UsageQuota.of([call(0, 0.2, 0.1)]).tokensPerPercent, isNull);
  });

  test('while tracing, a call keeps its answer as printed, not its '
      'request', () {
    final traces = <UsageTrace>[];
    meter = ClaudeUsageMeter(
      record: (call, {trace}) {
        kept.add(call);
        if (trace != null) traces.add(trace);
      },
      session: () => 's1',
      tracing: () => true,
      clock: () => now,
    );
    meter
      ..receive({'type': 'system', 'subtype': 'status', 'status': 'requesting'})
      ..receive(
        event({
          'type': 'message_start',
          'message': {
            'id': 'msg_1',
            'usage': {'input_tokens': 10},
          },
        }),
      )
      ..receive(
        event({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': '好的'},
        }),
      )
      ..receive(event({'type': 'message_stop'}))
      // Seen only whole: its message.
      ..receive(
        assistant('msg_2', {
          'input_tokens': 5,
          'output_tokens': 7,
        }, parent: 't1'),
      )
      ..receive({'type': 'result'});

    expect(kept, hasLength(2));
    expect(traces, hasLength(2));
    expect(kept.map((call) => call.traceId), traces.map((trace) => trace.id));
    final streamed = UsageTrace.fromJson(traces.first.toJson())!;
    expect(streamed.answerOnly, isTrue);
    expect(streamed.request, isNull);
    expect(
      streamed.received.single.body,
      allOf(
        startsWith('event: message_start\ndata: {'),
        contains('"text":"好的"'),
        endsWith('event: message_stop\ndata: {"type":"message_stop"}\n\n'),
      ),
    );
    expect(traces.last.received.single.body, contains('"id":"msg_2"'));
  });

  test('while tracing, _Call.events truncates in real time once over budget '
      'and appends a truncation marker without unbounded growth', () {
    final traces = <UsageTrace>[];
    meter = ClaudeUsageMeter(
      record: (call, {trace}) {
        kept.add(call);
        if (trace != null) traces.add(trace);
      },
      session: () => 's1',
      tracing: () => true,
      maxTraceBody: 256,
      clock: () => now,
    );

    // Streamed call exceeding 256 chars across many deltas.
    meter.receive(
      event({
        'type': 'message_start',
        'message': {
          'id': 'msg_big_stream',
          'usage': {'input_tokens': 10},
        },
      }),
    );
    for (var i = 0; i < 40; i++) {
      meter.receive(
        event({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': 'chunk-$i-${'z' * 30}'},
        }),
      );
    }
    meter.receive(event({'type': 'message_stop'}));

    // Whole assistant call exceeding 256 chars.
    meter.receive(
      assistant('msg_big_whole', {
        'input_tokens': 5,
        'output_tokens': 7,
      }, parent: 't1'),
    );
    meter.receive({
      'type': 'assistant',
      'parent_tool_use_id': 't1',
      'message': {
        'id': 'msg_big_whole',
        'usage': {'input_tokens': 5, 'output_tokens': 9},
        'content': [
          {'type': 'text', 'text': 'w' * 500},
        ],
      },
    });
    meter.receive({'type': 'result'});

    expect(traces, hasLength(2));
    final streamed = UsageTrace.fromJson(traces.first.toJson())!;
    expect(streamed.received.single.truncated, isTrue);
    expect(
      streamed.received.single.body,
      endsWith(UsageTraceMessage.truncationMarker),
    );
    expect(
      streamed.received.single.body.length,
      lessThanOrEqualTo(256 + UsageTraceMessage.truncationMarker.length),
    );
    // Late chunks were dropped in real time instead of accumulating.
    expect(streamed.received.single.body, isNot(contains('chunk-39')));
    expect(
      UsageTraceMessage.truncationMarker
          .allMatches(streamed.received.single.body)
          .length,
      1,
    );

    final whole = UsageTrace.fromJson(traces.last.toJson())!;
    expect(whole.received.single.truncated, isTrue);
    expect(
      whole.received.single.body,
      endsWith(UsageTraceMessage.truncationMarker),
    );
    expect(
      whole.received.single.body.length,
      lessThanOrEqualTo(256 + UsageTraceMessage.truncationMarker.length),
    );
  });

  test('without tracing, no answer kept', () {
    meter
      ..receive(
        event({
          'type': 'message_start',
          'message': {
            'id': 'msg_1',
            'usage': {'input_tokens': 10},
          },
        }),
      )
      ..receive(event({'type': 'message_stop'}));
    expect(kept.single.traceId, isNull);
  });

  test('the main agent\'s calls take what filled the context as the CLI '
      'counted it, the conversation\'s share grown to the call', () {
    const detail = ContextDetail(
      systemPrompt: [ContextItem('core', 3000)],
      systemTools: [ContextItem('Bash', 1000)],
      deferredTools: [ContextItem('WebFetch', 500, loaded: false)],
      mcpTools: [ContextItem('click', 400, group: 'baocode')],
      memoryFiles: [ContextItem('/a/CLAUDE.md', 200)],
      skills: [ContextItem('loop', 100)],
      toolUses: [ContextItem('Bash', 100, results: 900)],
      userMessages: 500,
      assistantMessages: 400,
      toolCalls: 100,
      toolResults: 1000,
    );
    meter = ClaudeUsageMeter(
      record: (call, {trace}) => kept.add(call),
      session: () => 's1',
      makeup: () => detail,
      clock: () => now,
    );
    meter
      ..receive(
        event({
          'type': 'message_start',
          'message': {
            'id': 'msg_1',
            // 4,700 the same, 4,000 the conversation's: twice as counted.
            'usage': {'input_tokens': 700, 'cache_read_input_tokens': 8000},
          },
        }),
      )
      ..receive(event({'type': 'message_stop'}))
      ..receive(assistant('msg_2', {'input_tokens': 50}, parent: 't1'))
      ..receive({'type': 'result'});

    final context = kept.first.context!;
    expect(
      (context.system, context.tools, context.mcp, context.memory),
      (3000, 1000, 400, 200),
    );
    expect(context.skills, 100);
    expect(
      (context.user, context.assistant, context.toolUse, context.toolResult),
      (1000, 800, 200, 2000),
    );
    expect(context.total, 8700);
    expect(context.detail!.shape!.tools, {
      'Bash': 1000,
      'mcp__baocode__click': 400,
    });
    expect(context.detail!.results, {'Bash': 1800});
    // A subagent's context is its own, not counted.
    expect(kept.last.context, isNull);
  });

  test('a stream cut off does not take the next one\'s usage: the context '
      'goes on with each request (#971)', () {
    Map<String, Object?> start(String id) => event({
      'type': 'message_start',
      'message': {
        'id': id,
        'model': 'gpt-6.1-sol',
        // The proxy's: told only at the end.
        'usage': {'input_tokens': 0, 'output_tokens': 0},
      },
    });
    Map<String, Object?> end(int input) => event({
      'type': 'message_delta',
      'delta': {'stop_reason': 'tool_use'},
      'usage': {'input_tokens': input, 'output_tokens': 100},
    });

    meter
      ..receive(start('msg_1'))
      ..receive(end(140000))
      ..receive(event({'type': 'message_stop'}));
    expect(meter.mainContextTokens, 140100);

    // Cut off: no end, then asked again.
    meter
      ..receive(start('msg_2'))
      ..receive(start('msg_3'))
      ..receive(end(150000))
      ..receive(event({'type': 'message_stop'}));
    expect(meter.mainContextTokens, 150100);

    meter
      ..receive(start('msg_4'))
      ..receive(end(239000))
      ..receive(event({'type': 'message_stop'}));
    expect(meter.mainContextTokens, 239100);
  });
}
