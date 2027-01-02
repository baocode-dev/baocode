import 'dart:convert';
import 'dart:io';

import 'package:bao_websearch/bao_websearch.dart';
import 'package:baocode/models/model_provider.dart';
import 'package:baocode/models/proxy/model_proxy.dart';
import 'package:baocode/models/upstream.dart';
import 'package:flutter_test/flutter_test.dart';

/// An upstream on this machine: answers each request with [reply], and
/// keeps what it was asked.
class FakeUpstream {
  FakeUpstream._(this._server);

  static Future<FakeUpstream> start() async {
    final upstream = FakeUpstream._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    upstream._server.listen(upstream._handle);
    return upstream;
  }

  final HttpServer _server;
  final List<
    ({String path, String query, Map<String, String> headers, Object? body})
  >
  requests = [];

  /// The status, and the lines of the answer.
  (int, List<String>) Function(Object? body) reply = (_) => (200, const []);

  String get base => 'http://127.0.0.1:${_server.port}/v1';

  Future<void> _handle(HttpRequest request) async {
    final text = await utf8.decodeStream(request);
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(','));
    final body = text.isEmpty ? null : jsonDecode(text);
    requests.add((
      path: request.uri.path,
      query: request.uri.query,
      headers: headers,
      body: body,
    ));
    final (status, lines) = reply(body);
    request.response.statusCode = status;
    for (final line in lines) {
      request.response.write('$line\n');
    }
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

/// What the proxy answered: its status, and its events' data, in order.
typedef ProxyAnswer = ({
  int status,
  String text,
  List<Map<String, Object?>> data,
});

Future<ProxyAnswer> post(
  Uri url,
  Map<String, Object?> body, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    return (
      status: response.statusCode,
      text: text,
      data: [
        for (final line in const LineSplitter().convert(text))
          if (line.startsWith('data: ') && line != 'data: [DONE]')
            (jsonDecode(line.substring(6)) as Map).cast<String, Object?>(),
      ],
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  late FakeUpstream upstream;
  late ModelProxy proxy;
  late ModelProvider provider;
  final errors = <String?>[];

  const tools = [
    {
      'name': 'Read',
      'description': 'Reads a file',
      'input_schema': {
        'type': 'object',
        'properties': {
          'file_path': {'type': 'string'},
        },
      },
    },
  ];

  setUp(() async {
    // Real sockets, on this machine: not the test binding's 400s.
    HttpOverrides.global = null;
    upstream = await FakeUpstream.start();
    errors.clear();
    provider = ModelProvider(
      id: 'gw',
      name: 'Gateway',
      protocol: ProviderProtocol.openaiChat,
      baseUrl: upstream.base,
      models: const [
        ProviderModel(id: 'gpt-5'),
        ProviderModel(id: 'plain'),
      ],
    );
    proxy = ModelProxy(
      provider: (id) => id == provider.id ? provider : null,
      key: (_) async => 'sk-upstream',
      onError: (_, error) => errors.add(error),
      findProxy: (_) => 'DIRECT',
      token: 'tok',
    );
  });

  tearDown(() async {
    await proxy.close();
    await upstream.close();
  });

  Future<Uri> messages([String path = '']) async {
    final endpoint = await proxy.endpoint('gw');
    expect(endpoint.token, 'tok');
    return Uri.parse('${endpoint.baseUrl}/v1/messages$path');
  }

  test('listens on this machine only, and answers only its token', () async {
    final url = await messages();
    expect(url.host, '127.0.0.1');
    final none = await post(url, {'model': 'gpt-5', 'messages': []});
    expect(none.status, 401);
    expect(jsonDecode(none.text), {
      'type': 'error',
      'error': {
        'type': 'authentication_error',
        'message': 'Not this proxy\'s token',
      },
    });
    final wrong = await post(
      url,
      {'model': 'gpt-5', 'messages': []},
      headers: {'x-api-key': 'tik'},
    );
    expect(wrong.status, 401);
    expect(upstream.requests, isEmpty);
  });

  test('counts tokens itself, as an estimate', () async {
    final answer = await post(
      await messages('/count_tokens'),
      {
        'model': 'gpt-5',
        'system': 'Be brief.',
        'messages': [
          {'role': 'user', 'content': 'hello there'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(answer.status, 200);
    final tokens = (jsonDecode(answer.text) as Map)['input_tokens'] as int;
    expect(tokens, greaterThan(5));
    expect(upstream.requests, isEmpty);
  });

  test("capMaxTokens caps what was asked over the model's most, and "
      "brings a thinking budget under it", () {
    final model = ProviderModel(id: 'm', maxOutputTokens: 2000);
    // Over it: comes down to the cap, the thinking budget with it, copying
    // the thinking map so extra fields stay and the original is untouched.
    final originalThinking = <String, Object?>{
      'type': 'enabled',
      'budget_tokens': 3000,
      'display': 'summarized',
    };
    final big = {'max_tokens': 4000, 'thinking': originalThinking};
    capMaxTokens(big, model);
    expect(big, {
      'max_tokens': 2000,
      'thinking': {
        'type': 'enabled',
        'budget_tokens': 1999,
        'display': 'summarized',
      },
    });
    expect(originalThinking['budget_tokens'], 3000);
    expect(identical(big['thinking'], originalThinking), isFalse);
    // A cap of 1024: no thinking within it (the API wants at least 1024
    // and below the cap, so none is left).
    final tight = {
      'max_tokens': 2000,
      'thinking': {'type': 'enabled', 'budget_tokens': 1500},
    };
    capMaxTokens(tight, const ProviderModel(id: 'm', maxOutputTokens: 1024));
    expect(tight, {
      'max_tokens': 1024,
      'thinking': {'type': 'disabled'},
    });
    // Under it, or at none: as it came. A probe and a small ask are not
    // cut.
    final small = {'max_tokens': 400};
    capMaxTokens(small, model);
    expect(small, {'max_tokens': 400});
    final probe = {'max_tokens': 1};
    capMaxTokens(probe, model);
    expect(probe, {'max_tokens': 1});
    // None asked: the model's own default stands.
    final none = <String, Object?>{};
    capMaxTokens(none, model);
    expect(none, isEmpty);
    // No cap set: as it came.
    final uncapped = {'max_tokens': 8000};
    capMaxTokens(uncapped, const ProviderModel(id: 'm'));
    expect(uncapped, {'max_tokens': 8000});
    // Over the cap with a budget under it: the ask comes down, the
    // budget stays (it is under what it may answer within).
    final under = {
      'max_tokens': 4000,
      'thinking': {'type': 'enabled', 'budget_tokens': 1000},
    };
    capMaxTokens(under, model);
    expect(under, {
      'max_tokens': 2000,
      'thinking': {'type': 'enabled', 'budget_tokens': 1000},
    });
    final off = {
      'max_tokens': 4000,
      'thinking': {'type': 'disabled'},
    };
    capMaxTokens(off, model);
    expect(off, {
      'max_tokens': 2000,
      'thinking': {'type': 'disabled'},
    });
    // An explicit cap over the model's own: it says the last word.
    final said = {'max_tokens': 3000};
    capMaxTokens(said, model, maxOutputTokens: 500);
    expect(said, {'max_tokens': 500});
    // A non-positive cap: none, as it came.
    final zero = {'max_tokens': 3000};
    capMaxTokens(zero, model, maxOutputTokens: 0);
    expect(zero, {'max_tokens': 3000});
  });

  test('an image is estimated as one, not as its base64', () {
    Map<String, Object?> screenshot(String data) => {
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 't1',
              'content': [
                {'type': 'text', 'text': 'shot'},
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': 'image/png',
                    'data': data,
                  },
                },
              ],
            },
          ],
        },
      ],
    };
    final small = estimateInputTokens(screenshot('AAAA'));
    final large = estimateInputTokens(screenshot('A' * 400000));
    expect(large, small);
    expect(large, inInclusiveRange(1000, 2000));
  });

  test('Chat Completions: a tool call goes out and its stream comes back '
      'as Anthropic\'s', () async {
    upstream.reply = (_) => (
      200,
      [
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Reading."},"finish_reason":null}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"Read","arguments":"{\\"file_path\\":"}}]},"finish_reason":null}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"a.txt\\"}"}}]},"finish_reason":null}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}',
        '',
        'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[],"usage":{"prompt_tokens":11,"completion_tokens":7,"total_tokens":18}}',
        '',
        'data: [DONE]',
      ],
    );
    final answer = await post(
      await messages(),
      {
        'model': 'gpt-5(high)',
        'max_tokens': 1000,
        'stream': true,
        'system': 'You are Claude Code.',
        'tools': tools,
        'messages': [
          {'role': 'user', 'content': 'read a.txt'},
          {
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_0',
                'name': 'Read',
                'input': {'file_path': 'b.txt'},
              },
            ],
          },
          {
            'role': 'user',
            'content': [
              {'type': 'tool_result', 'tool_use_id': 'toolu_0', 'content': 'B'},
            ],
          },
        ],
      },
      headers: {'x-api-key': 'tok'},
    );

    // What went upstream: OpenAI's request, its key, the effort asked for.
    final sent = upstream.requests.single;
    expect(sent.path, '/v1/chat/completions');
    expect(sent.headers['authorization'], 'Bearer sk-upstream');
    final body = sent.body! as Map;
    expect(body['model'], 'gpt-5');
    expect(body['stream'], isTrue);
    expect(body['stream_options'], {'include_usage': true});
    expect(body['reasoning_effort'], 'high');
    expect((body['tools'] as List).single, {
      'type': 'function',
      'function': {
        'name': 'Read',
        'description': 'Reads a file',
        'parameters': {
          'type': 'object',
          'properties': {
            'file_path': {'type': 'string'},
          },
        },
      },
    });
    final sentMessages = (body['messages'] as List).cast<Map>();
    expect(sentMessages.map((m) => m['role']), [
      'system',
      'user',
      'assistant',
      'tool',
    ]);
    expect(sentMessages[2]['tool_calls'], [
      {
        'id': 'toolu_0',
        'type': 'function',
        'function': {'name': 'Read', 'arguments': '{"file_path":"b.txt"}'},
      },
    ]);
    expect(sentMessages[3], {
      'role': 'tool',
      'tool_call_id': 'toolu_0',
      'name': 'Read',
      'content': 'B',
    });

    // What came back: Anthropic's events.
    expect(answer.status, 200);
    final types = [for (final event in answer.data) event['type']];
    expect(types.first, 'message_start');
    expect(types.last, 'message_stop');
    final starts = [
      for (final event in answer.data)
        if (event['type'] == 'content_block_start')
          event['content_block']! as Map,
    ];
    expect(starts.map((block) => block['type']), ['text', 'tool_use']);
    expect(starts[1]['id'], 'call_1');
    expect(starts[1]['name'], 'Read');
    final arguments = [
      for (final event in answer.data)
        if (event case {
          'type': 'content_block_delta',
          'delta': {
            'type': 'input_json_delta',
            'partial_json': final String json,
          },
        })
          json,
    ].join();
    expect(jsonDecode(arguments), {'file_path': 'a.txt'});
    final delta = answer.data.lastWhere((e) => e['type'] == 'message_delta');
    expect((delta['delta']! as Map)['stop_reason'], 'tool_use');
    expect((delta['usage']! as Map)['output_tokens'], 7);
    expect(errors, [null]);
  });

  test('a model with no effort, or Disable, is not asked to think', () async {
    upstream.reply = (_) => (
      200,
      [
        'data: {"id":"c","choices":[{"index":0,"delta":{"content":"hi"},"finish_reason":"stop"}]}',
        'data: [DONE]',
      ],
    );
    await post(
      await messages(),
      {
        'model': 'plain',
        'stream': true,
        'thinking': {'type': 'enabled', 'budget_tokens': 4000},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(
      (upstream.requests.single.body! as Map).containsKey('reasoning_effort'),
      isFalse,
    );
    await post(
      await messages(),
      {
        'model': 'gpt-5(none)',
        'stream': true,
        'thinking': {'type': 'enabled', 'budget_tokens': 4000},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(
      (upstream.requests.last.body! as Map).containsKey('reasoning_effort'),
      isFalse,
    );
  });

  test('suffix-less proxied requests honor output_config.effort and respect '
      'thinking disabled and explicit suffix priority', () async {
    upstream.reply = (_) => (
      200,
      [
        'data: {"id":"c","choices":[{"index":0,"delta":{"content":"hi"},"finish_reason":"stop"}]}',
        'data: [DONE]',
      ],
    );
    await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': true,
        'output_config': {'effort': 'high'},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect((upstream.requests.last.body! as Map)['reasoning_effort'], 'high');

    // Explicit suffix beats output_config.effort.
    await post(
      await messages(),
      {
        'model': 'gpt-5(low)',
        'stream': true,
        'output_config': {'effort': 'high'},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect((upstream.requests.last.body! as Map)['reasoning_effort'], 'low');

    // Explicit thinking.type == 'disabled' suppresses output_config.effort.
    await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': true,
        'thinking': {'type': 'disabled'},
        'output_config': {'effort': 'high'},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(
      (upstream.requests.last.body! as Map).containsKey('reasoning_effort'),
      isFalse,
    );

    // Model with empty effortLevels never receives reasoning_effort.
    provider = provider.copyWith(
      models: const [
        ProviderModel(id: 'gpt-5'),
        ProviderModel(id: 'no-effort', efforts: []),
      ],
    );
    await post(
      await messages(),
      {
        'model': 'no-effort',
        'stream': true,
        'output_config': {'effort': 'high'},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(
      (upstream.requests.last.body! as Map).containsKey('reasoning_effort'),
      isFalse,
    );
  });

  test('resolveBodyEffort honors thinking budget only when enabled', () {
    expect(
      ModelProxy.resolveBodyEffort(
        {
          'thinking': {'type': 'enabled', 'budget_tokens': 4000},
        },
        const ['low', 'medium', 'high'],
        acceptThinkingBudget: false,
      ),
      '',
    );
    expect(
      ModelProxy.resolveBodyEffort(
        {
          'thinking': {'type': 'enabled', 'budget_tokens': 4000},
        },
        const ['low', 'medium', 'high'],
        acceptThinkingBudget: true,
      ),
      'medium',
    );
    expect(
      ModelProxy.resolveBodyEffort(
        {
          'thinking': {'type': 'adaptive'},
        },
        const ['low', 'high'],
        acceptThinkingBudget: true,
      ),
      'high',
    );
    expect(
      ModelProxy.resolveBodyEffort(
        {
          'thinking': {'type': 'disabled'},
          'output_config': {'effort': 'high'},
        },
        const ['low', 'high'],
        acceptThinkingBudget: true,
      ),
      '',
    );
    expect(
      ModelProxy.resolveBodyEffort(
        {
          'thinking': {'type': 'enabled', 'budget_tokens': 4000},
        },
        const [],
        acceptThinkingBudget: true,
      ),
      '',
    );
  });

  test('an upstream\'s error goes back as Anthropic\'s, and is told', () async {
    upstream.reply = (_) => (401, ['{"error":{"message":"bad key"}}']);
    final answer = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(answer.status, 401);
    expect(jsonDecode(answer.text), {
      'type': 'error',
      'error': {'type': 'authentication_error', 'message': 'HTTP 401: bad key'},
    });
    expect(errors, ['HTTP 401: bad key']);
  });

  test('Chat Completions without streaming', () async {
    upstream.reply = (_) => (
      200,
      [
        jsonEncode({
          'id': 'c2',
          'model': 'gpt-5',
          'choices': [
            {
              'index': 0,
              'message': {'role': 'assistant', 'content': 'Done.'},
              'finish_reason': 'stop',
            },
          ],
          'usage': {'prompt_tokens': 3, 'completion_tokens': 2},
        }),
      ],
    );
    final answer = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(answer.status, 200);
    final message = jsonDecode(answer.text) as Map;
    expect(message['type'], 'message');
    expect(message['content'], [
      {'type': 'text', 'text': 'Done.'},
    ]);
    expect(message['stop_reason'], 'end_turn');
  });

  test('Responses: a tool call goes out and its stream comes back as '
      'Anthropic\'s', () async {
    provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
    upstream.reply = (_) => (
      200,
      [
        'event: response.created',
        'data: {"type":"response.created","response":{"id":"resp_1","model":"gpt-5"}}',
        '',
        'data: {"type":"response.output_item.added","item":{"type":"function_call","call_id":"call_9","name":"Read"},"output_index":0}',
        'data: {"type":"response.function_call_arguments.delta","delta":"{\\"file_path\\":\\"a.txt\\"}","output_index":0}',
        'data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_9","name":"Read","arguments":"{\\"file_path\\":\\"a.txt\\"}"},"output_index":0}',
        'data: {"type":"response.completed","response":{"usage":{"input_tokens":5,"output_tokens":4}}}',
      ],
    );
    final answer = await post(
      await messages(),
      {
        'model': 'gpt-5(low)',
        'stream': true,
        'tools': tools,
        'messages': [
          {'role': 'user', 'content': 'read a.txt'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    final sent = upstream.requests.single;
    expect(sent.path, '/v1/responses');
    final body = sent.body! as Map;
    expect(body['model'], 'gpt-5');
    expect(body['stream'], isTrue);
    expect(body['reasoning'], {'effort': 'low', 'summary': 'auto'});
    expect((body['tools'] as List).single, containsPair('name', 'Read'));
    expect(
      (body['input'] as List).cast<Map>().map((item) => item['role']),
      contains('user'),
    );

    final starts = [
      for (final event in answer.data)
        if (event['type'] == 'content_block_start')
          event['content_block']! as Map,
    ];
    expect(starts.single['type'], 'tool_use');
    expect(starts.single['id'], 'call_9');
    final delta = answer.data.lastWhere((e) => e['type'] == 'message_delta');
    expect((delta['delta']! as Map)['stop_reason'], 'tool_use');
    expect(answer.data.last['type'], 'message_stop');
  });

  test('Responses maps non-stream context_length_exceeded to 400 and keeps '
      'real upstream failures at 502', () async {
    provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
    upstream.reply = (_) => (
      200,
      const [
        'data: {"type":"response.failed","response":{"id":"resp_ctx","status":"failed","error":{"code":"context_length_exceeded","message":"context_length_exceeded"}}}',
        '',
      ],
    );
    final tooLong = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': false,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(tooLong.status, 400);
    expect(
      ((jsonDecode(tooLong.text) as Map)['error'] as Map)['type'],
      'invalid_request_error',
    );

    upstream.reply = (_) => (
      200,
      const [
        'data: {"type":"response.failed","response":{"id":"resp_err","status":"failed","error":{"code":"server_error","message":"upstream boom"}}}',
        '',
      ],
    );
    final failure = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': false,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(failure.status, 502);
  });

  test('Responses maps non-stream rate_limit_exceeded to 429 and keeps '
      'server_error at 502 and context_length_exceeded at 400', () async {
    provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
    upstream.reply = (_) => (
      200,
      const [
        'data: {"type":"response.failed","response":{"id":"resp_rl","status":"failed","error":{"code":"rate_limit_exceeded","message":"Rate limit reached for gpt-5"}}}',
        '',
      ],
    );
    final limited = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': false,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(limited.status, 429);
    final error = (jsonDecode(limited.text) as Map)['error'] as Map;
    expect(error['type'], 'rate_limit_error');
    expect(error['message'], 'Rate limit reached for gpt-5');

    upstream.reply = (_) => (
      200,
      const [
        'data: {"type":"response.failed","response":{"id":"resp_err","status":"failed","error":{"code":"server_error","message":"upstream boom"}}}',
        '',
      ],
    );
    final failure = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': false,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(failure.status, 502);
    expect(
      ((jsonDecode(failure.text) as Map)['error'] as Map)['type'],
      'api_error',
    );

    upstream.reply = (_) => (
      200,
      const [
        'data: {"type":"response.failed","response":{"id":"resp_ctx","status":"failed","error":{"code":"context_length_exceeded","message":"context_length_exceeded"}}}',
        '',
      ],
    );
    final tooLong = await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': false,
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(tooLong.status, 400);
    expect(
      ((jsonDecode(tooLong.text) as Map)['error'] as Map)['type'],
      'invalid_request_error',
    );
  });

  test('Responses forwards max_tokens as max_output_tokens', () async {
    provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
    upstream.reply = (_) => (200, const []);
    await post(
      await messages(),
      {
        'model': 'gpt-5(low)',
        'max_tokens': 4096,
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'summarize'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    final body = upstream.requests.single.body! as Map;
    expect(body['max_output_tokens'], 4096);
  });

  test('OpenAI Chat Completions and Responses: a request over the '
      'model\'s most is capped, a small ask is not', () async {
    // Chat Completions: capped, a summary ask left as it came.
    provider = provider.copyWith(
      models: [const ProviderModel(id: 'gpt-5', maxOutputTokens: 2000)],
    );
    upstream.reply = (_) => (200, const []);
    await post(
      await messages(),
      {
        'model': 'gpt-5',
        'max_tokens': 4000,
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'write'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect((upstream.requests.single.body! as Map)['max_tokens'], 2000);
    // Responses: the cap reaches `max_output_tokens` the same way.
    provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
    await post(
      await messages(),
      {
        'model': 'gpt-5(low)',
        'max_tokens': 4096,
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'summarize'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect((upstream.requests.last.body! as Map)['max_output_tokens'], 2000);
    // A summary ask under the cap: not cut.
    await post(
      await messages(),
      {
        'model': 'gpt-5(low)',
        'max_tokens': 400,
        'stream': true,
        'messages': [
          {'role': 'user', 'content': 'summarize'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect((upstream.requests.last.body! as Map)['max_output_tokens'], 400);
  });

  test('a count of tokens is left as it came, over the model\'s most or '
      'not', () async {
    provider = provider.copyWith(
      models: [const ProviderModel(id: 'gpt-5', maxOutputTokens: 2000)],
    );
    final answer = await post(
      await messages('/count_tokens'),
      {
        'model': 'gpt-5',
        'max_tokens': 8000,
        'system': 'Be brief.',
        'messages': [
          {'role': 'user', 'content': 'hello there'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    expect(answer.status, 200);
    expect((jsonDecode(answer.text) as Map)['input_tokens'], isA<int>());
    expect(upstream.requests, isEmpty);
  });

  group('Fast mode', () {
    for (final fast in [false, true]) {
      test(
        'Responses uses Fast only when the model requests it ($fast)',
        () async {
          provider = provider.copyWith(
            protocol: ProviderProtocol.openaiResponses,
          );
          upstream.reply = (_) => (200, const []);
          await post(
            await messages(),
            {
              'model': fast ? 'gpt-5(high;fast)' : 'gpt-5(high)',
              'stream': true,
              'messages': [
                {'role': 'user', 'content': 'hi'},
              ],
            },
            headers: {'authorization': 'Bearer tok'},
          );
          final sent = upstream.requests.single.body! as Map;
          expect(sent['model'], 'gpt-5');
          expect(sent['reasoning'], containsPair('effort', 'high'));
          expect(sent['service_tier'], fast ? 'priority' : isNull);
        },
      );
    }

    for (final explicit in <Map<String, Object?>>[
      {'speed': 'fast'},
      {'service_tier': 'fast'},
      {'service_tier': 'priority'},
      {'speed': 'standard'},
      {'service_tier': 'auto'},
      {'service_tier': 'default'},
    ]) {
      for (final fast in [false, true]) {
        test('Responses respects $explicit with Fast $fast', () async {
          provider = provider.copyWith(
            protocol: ProviderProtocol.openaiResponses,
          );
          upstream.reply = (_) => (200, const []);
          await post(
            await messages(),
            {
              'model': fast ? 'gpt-5(high;fast)' : 'gpt-5(high)',
              'stream': true,
              'messages': [],
              ...explicit,
            },
            headers: {'authorization': 'Bearer tok'},
          );
          final sent = upstream.requests.single.body! as Map;
          expect(
            sent['service_tier'],
            explicit.values.any((v) => v == 'fast' || v == 'priority')
                ? 'priority'
                : isNull,
          );
        });
      }
    }

    test('Chat Completions ignores the Fast model suffix', () async {
      upstream.reply = (_) => (200, const []);
      await post(
        await messages(),
        {'model': 'gpt-5(high;fast)', 'stream': true, 'messages': []},
        headers: {'authorization': 'Bearer tok'},
      );
      expect(
        upstream.requests.single.body! as Map,
        isNot(contains('service_tier')),
      );
    });

    group('Magpie Messages', () {
      late FakeUpstream magpieUpstream;
      late ModelProxy magpieProxy;
      late ModelProvider magpie;
      late ModelProvider plainAnthropic;

      setUp(() async {
        magpieUpstream = await FakeUpstream.start();
        final origin = Uri.parse(magpieUpstream.base).origin;
        magpie = ModelProvider(
          id: 'magpie',
          name: 'magpie',
          baseUrl: origin,
          auth: ProviderAuth.bearer,
          follows: 'magpie',
          headers: const {'x-model': '{{ANTHROPIC_MODEL}}'},
          models: const [
            ProviderModel(id: 'codex/gpt-6.2-astra', fast: true),
            ProviderModel(id: 'claude/claude-opus-5-5'),
          ],
        );
        plainAnthropic = ModelProvider(
          id: 'an',
          name: 'Anthropic',
          baseUrl: origin,
          auth: ProviderAuth.apiKey,
          models: const [ProviderModel(id: 'codex/gpt-6.2-astra', fast: true)],
        );
        magpieProxy = ModelProxy(
          provider: (id) => {'magpie': magpie, 'an': plainAnthropic}[id],
          key: (_) async => 'magpie-baocode',
          onError: (_, error) => errors.add(error),
          findProxy: (_) => 'DIRECT',
          token: 'tok',
        );
      });

      tearDown(() async {
        await magpieProxy.close();
        await magpieUpstream.close();
      });

      Future<Uri> urlFor(String id, [String path = '']) async => Uri.parse(
        '${(await magpieProxy.endpoint(id)).baseUrl}/v1/messages$path',
      );

      test('injects speed: fast and strips (;fast) when Fast is on', () async {
        magpieUpstream.reply = (_) => (200, const ['{"id":"m1"}']);
        final answer = await post(
          await urlFor('magpie'),
          {
            'model': 'codex/gpt-6.2-astra(;fast)',
            'max_tokens': 100,
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        expect(answer.status, 200);
        final sent = magpieUpstream.requests.single;
        expect(sent.path, '/v1/messages');
        expect(sent.headers['x-model'], 'codex/gpt-6.2-astra');
        final body = sent.body! as Map;
        expect(body['model'], 'codex/gpt-6.2-astra');
        expect(body['speed'], 'fast');
      });

      test('omits speed when Fast is off', () async {
        magpieUpstream.reply = (_) => (200, const ['{"id":"m1"}']);
        await post(
          await urlFor('magpie'),
          {
            'model': 'codex/gpt-6.2-astra',
            'max_tokens': 100,
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        final body = magpieUpstream.requests.single.body! as Map;
        expect(body['model'], 'codex/gpt-6.2-astra');
        expect(body, isNot(contains('speed')));
      });

      test('preserves an explicit speed already in the request body', () async {
        magpieUpstream.reply = (_) => (200, const ['{"id":"m1"}']);
        await post(
          await urlFor('magpie'),
          {
            'model': 'codex/gpt-6.2-astra(;fast)',
            'speed': 'standard',
            'max_tokens': 100,
            'messages': [],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        final body = magpieUpstream.requests.single.body! as Map;
        expect(body['model'], 'codex/gpt-6.2-astra');
        expect(body['speed'], 'standard');
      });

      test('strips (;fast) without injecting speed on count_tokens', () async {
        magpieUpstream.reply = (_) => (200, const ['{"input_tokens":12}']);
        final answer = await post(
          await urlFor('magpie', '/count_tokens'),
          {
            'model': 'codex/gpt-6.2-astra(;fast)',
            'messages': [
              {'role': 'user', 'content': 'hi'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        expect(answer.status, 200);
        final sent = magpieUpstream.requests.single;
        expect(sent.path, '/v1/messages/count_tokens');
        final body = sent.body! as Map;
        expect(body['model'], 'codex/gpt-6.2-astra');
        expect(body, isNot(contains('speed')));
      });

      test('does not inject speed for models without priority or non-Magpie '
          'Anthropic providers', () async {
        magpieUpstream.reply = (_) => (200, const ['{"id":"m1"}']);
        await post(
          await urlFor('magpie'),
          {
            'model': 'claude/claude-opus-5-5(;fast)',
            'max_tokens': 100,
            'messages': [],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        final noTier = magpieUpstream.requests.last.body! as Map;
        expect(noTier['model'], 'claude/claude-opus-5-5');
        expect(noTier, isNot(contains('speed')));

        await post(
          await urlFor('an'),
          {
            'model': 'codex/gpt-6.2-astra(;fast)',
            'max_tokens': 100,
            'messages': [],
          },
          headers: {'x-api-key': 'tok'},
        );
        final nonMagpie = magpieUpstream.requests.last.body! as Map;
        expect(nonMagpie['model'], 'codex/gpt-6.2-astra');
        expect(nonMagpie, isNot(contains('speed')));
      });
    });
  });

  group('prompt_cache_key', () {
    const session = '3f1c2a9e-0d4b-4c6e-9a7f-1b2c3d4e5f60';
    Map<String, Object?> request(String userId) => {
      'metadata': {'user_id': userId},
    };

    test('is the session\'s, hashed: the same for each of its requests, '
        'another for another session', () {
      final key = promptCacheKey(
        request(jsonEncode({'device_id': 'd', 'session_id': session})),
      );
      expect(key, matches(RegExp(r'^baocode-[0-9a-f]{32}$')));
      expect(key, isNot(contains(session)));
      // The older form names the same session.
      expect(
        promptCacheKey(request('user_abc_account__session_$session')),
        key,
      );
      expect(
        promptCacheKey(request(jsonEncode({'session_id': 'other'}))),
        isNot(key),
      );
    });

    test('is none without a session', () {
      expect(promptCacheKey(const {}), isNull);
      expect(promptCacheKey(request('')), isNull);
      expect(promptCacheKey(request('user_abc')), isNull);
      expect(promptCacheKey(request(jsonEncode({'device_id': 'd'}))), isNull);
    });

    test(
      '#307 falls back on the session header for a user_id the user set',
      () {
        final key = promptCacheKey(
          request(jsonEncode({'device_id': 'd', 'session_id': session})),
        );
        expect(promptCacheKey(request('abcdefghijk'), header: session), key);
        expect(promptCacheKey(const {}, header: session), key);
        // The body's own session is taken over the header.
        expect(
          promptCacheKey(
            request(jsonEncode({'session_id': session})),
            header: 'other',
          ),
          key,
        );
        expect(sessionId(request('abcdefghijk'), header: ' '), isNull);
      },
    );

    test(
      '#307 an overridden user_id still sends the key, by the header',
      () async {
        provider = provider.copyWith(
          protocol: ProviderProtocol.openaiResponses,
        );
        upstream.reply = (_) => (200, const []);
        final body = {
          'model': 'gpt-5',
          'stream': true,
          'metadata': {'user_id': 'abcdefghijk'},
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        };
        await post(
          await messages(),
          body,
          headers: {
            'authorization': 'Bearer tok',
            'x-claude-code-session-id': session,
          },
        );
        expect(
          (upstream.requests.last.body! as Map)['prompt_cache_key'],
          promptCacheKey(body, header: session),
        );
        expect(promptCacheKey(body, header: session), isNotNull);
      },
    );

    for (final protocol in [
      ProviderProtocol.openaiChat,
      ProviderProtocol.openaiResponses,
    ]) {
      test('goes to ${protocol.id} upstreams, unless turned off', () async {
        provider = provider.copyWith(protocol: protocol);
        upstream.reply = (_) => (200, const []);
        final body = {
          'model': 'gpt-5',
          'stream': true,
          'metadata': {
            'user_id': jsonEncode({'session_id': session}),
          },
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        };
        await post(
          await messages(),
          body,
          headers: {'authorization': 'Bearer tok'},
        );
        expect(
          (upstream.requests.last.body! as Map)['prompt_cache_key'],
          promptCacheKey(body),
        );

        provider = provider.copyWith(promptCacheKey: false);
        await post(
          await messages(),
          body,
          headers: {'authorization': 'Bearer tok'},
        );
        expect(
          (upstream.requests.last.body! as Map).containsKey('prompt_cache_key'),
          isFalse,
        );
      });
    }
  });

  test('an upstream is asked with the provider\'s custom headers, their '
      'variables filled, a key not overwritten', () async {
    const session = '3f1c2a9e-0d4b-4c6e-9a7f-1b2c3d4e5f60';
    provider = provider.copyWith(
      headers: {
        'x-session-id': '{{CLAUDE_SESSION_ID}}',
        'x-model': '{{ANTHROPIC_MODEL}}',
        'x-tenant': 'acme',
        // The user agent may be the upstream's own client's.
        'User-Agent': 'opencode/1.17.12',
        // A key must not go from here, and no auth header is overwritten.
        'authorization': 'Bearer nope',
        'x-api-key': 'nope',
      },
    );
    upstream.reply = (_) => (200, const []);
    await post(
      await messages(),
      {
        'model': 'gpt-5',
        'stream': true,
        'metadata': {
          'user_id': jsonEncode({'session_id': session}),
        },
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      headers: {'authorization': 'Bearer tok'},
    );
    final sent = upstream.requests.single.headers;
    expect(sent['x-session-id'], session);
    expect(sent['x-model'], 'gpt-5');
    expect(sent['x-tenant'], 'acme');
    expect(sent['user-agent'], 'opencode/1.17.12');
    expect(sent['authorization'], 'Bearer sk-upstream');
    expect(sent.containsKey('x-api-key'), isFalse);
  });

  test('a conversation goes to the upstream\'s own endpoint, a model\'s '
      'own address over it', () async {
    final origin = Uri.parse(upstream.base).origin;
    provider = provider.copyWith(
      endpointUrl: () => '$origin/gateway/chat',
      models: [
        const ProviderModel(id: 'gpt-5'),
        ProviderModel(id: 'plain', endpointUrl: '$origin/plain/chat'),
      ],
    );
    for (final (model, path) in [
      ('gpt-5', '/gateway/chat'),
      ('plain', '/plain/chat'),
    ]) {
      await post(
        await messages(),
        {
          'model': model,
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      expect(upstream.requests.last.path, path, reason: model);
    }
  });

  test('an unknown provider or endpoint is not found', () async {
    final endpoint = await proxy.endpoint('gw');
    final base = endpoint.baseUrl.replaceFirst('/p/gw', '');
    final unknown = await post(
      Uri.parse('$base/p/nope/v1/messages'),
      {'model': 'x', 'messages': []},
      headers: {'authorization': 'Bearer tok'},
    );
    expect(unknown.status, 404);
    final path = await post(
      Uri.parse('$base/elsewhere'),
      const {},
      headers: {'authorization': 'Bearer tok'},
    );
    expect(path.status, 404);
  });

  group('another upstream\'s model, and Anthropic\'s API', () {
    late FakeUpstream anthropic;
    late ModelProxy routing;
    late ModelProvider claude;

    setUp(() async {
      anthropic = await FakeUpstream.start();
      claude = ModelProvider(
        id: 'an',
        name: 'Claude',
        baseUrl: anthropic.base,
        auth: ProviderAuth.apiKey,
        headers: const {'x-tenant': 'acme'},
        roles: const ProviderRoles(subagent: '@gw/plain'),
      );
      routing = ModelProxy(
        provider: (id) => {'gw': provider, 'an': claude}[id],
        key: (id) async => 'sk-$id',
        onError: (_, error) => errors.add(error),
        findProxy: (_) => 'DIRECT',
        token: 'tok',
      );
    });

    tearDown(() async {
      await routing.close();
      await anthropic.close();
    });

    Future<Uri> on(String id, [String path = '']) async =>
        Uri.parse('${(await routing.endpoint(id)).baseUrl}/v1/messages$path');

    test('Anthropic\'s API: a request over the model\'s most is capped, '
        'its thinking budget with it', () async {
      claude = claude.copyWith(
        models: [
          const ProviderModel(id: 'claude-opus-4-5', maxOutputTokens: 2000),
        ],
      );
      const events = [
        'event: message_stop',
        'data: {"type":"message_stop"}',
        '',
      ];
      anthropic.reply = (_) => (200, events);
      final url = await on('an');
      final answer = await post(
        url,
        {
          'model': 'claude-opus-4-5',
          'stream': true,
          'max_tokens': 4000,
          'thinking': {'type': 'enabled', 'budget_tokens': 3000},
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      final sent = anthropic.requests.single;
      expect(sent.body, {
        'model': 'claude-opus-4-5',
        'stream': true,
        'max_tokens': 2000,
        'thinking': {'type': 'enabled', 'budget_tokens': 1999},
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      });
    });

    test('passes a request to Anthropic\'s API as it came, the key and '
        'its headers set here, and its stream back as it comes', () async {
      const events = [
        'event: message_start',
        'data: {"type":"message_start","message":{"id":"m1"}}',
        '',
        'event: message_stop',
        'data: {"type":"message_stop"}',
        '',
      ];
      anthropic.reply = (_) => (200, events);
      final body = {
        'model': 'claude-opus-4-5',
        'stream': true,
        'max_tokens': 100,
        'output_config': {'effort': 'high'},
        'messages': [
          {
            'role': 'user',
            'content': [
              {
                'type': 'text',
                'text': 'hi',
                'cache_control': {'type': 'ephemeral'},
              },
            ],
          },
        ],
      };
      final url = await on('an');
      final answer = await post(
        url.replace(query: 'beta=true'),
        body,
        headers: {
          'x-api-key': 'tok',
          'anthropic-version': '2023-06-01',
          'anthropic-beta': 'interleaved-thinking-2025-05-14',
          'user-agent': 'claude-cli/9.9.9 (external, cli)',
        },
      );
      expect(answer.status, 200);
      expect(answer.text, '${events.join('\n')}\n');
      final sent = anthropic.requests.single;
      expect(sent.path, '/v1/messages');
      expect(sent.body, body);
      expect(sent.headers['x-api-key'], 'sk-an');
      expect(sent.headers.containsKey('authorization'), isFalse);
      expect(sent.headers['anthropic-beta'], 'interleaved-thinking-2025-05-14');
      expect(sent.headers['anthropic-version'], '2023-06-01');
      expect(sent.headers['user-agent'], 'claude-cli/9.9.9 (external, cli)');
      expect(sent.headers['x-tenant'], 'acme');
      expect(upstream.requests, isEmpty);
      expect(errors.last, isNull);
    });

    test('a long session\'s request, megabytes, read and sent off the UI '
        'isolate, goes as it came; one that is not JSON is refused', () async {
      anthropic.reply = (_) => (200, const ['event: message_stop', '']);
      final body = {
        'model': 'claude-opus-4-5',
        'stream': true,
        'max_tokens': 100,
        'messages': [
          for (var i = 0; i < 40; i++)
            {
              'role': i.isEven ? 'user' : 'assistant',
              'content': '长会话 $i ' * 4000,
            },
        ],
      };
      final url = await on('an');
      final answer = await post(url, body, headers: {'x-api-key': 'tok'});
      expect(answer.status, 200);
      expect(anthropic.requests.single.body, body);

      final client = HttpClient();
      addTearDown(client.close);
      final broken = await client.postUrl(url);
      broken.headers.set('x-api-key', 'tok');
      broken.add(utf8.encode('{"messages": "${'x' * 400000}'));
      final refused = await broken.close();
      expect(refused.statusCode, 400);
      expect(await utf8.decodeStream(refused), contains('not JSON'));
    });

    test('a model of another upstream goes there, by its own name', () async {
      upstream.reply = (_) => (
        200,
        [
          'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"plain","choices":[{"index":0,"delta":{"role":"assistant","content":"Hi."},"finish_reason":"stop"}]}',
          '',
          'data: [DONE]',
        ],
      );
      final answer = await post(
        await on('an'),
        {
          'model': '@gw/plain',
          'max_tokens': 100,
          'output_config': {'effort': 'max'},
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      expect(anthropic.requests, isEmpty);
      final sent = upstream.requests.single;
      expect((sent.body! as Map)['model'], 'plain');
      expect((sent.body! as Map)['reasoning_effort'], 'max');
      expect(sent.headers['authorization'], 'Bearer sk-gw');

      // An effort the model does not offer is not asked for.
      provider = provider.copyWith(
        models: const [
          ProviderModel(id: 'plain', efforts: ['low', 'medium', 'high']),
        ],
      );
      upstream.requests.clear();
      final unoffered = await post(
        await on('an'),
        {
          'model': '@gw/plain',
          'max_tokens': 100,
          'output_config': {'effort': 'max'},
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(unoffered.status, 200);
      final plain = upstream.requests.single.body! as Map;
      expect(plain['model'], 'plain');
      expect(plain.containsKey('reasoning_effort'), isFalse);

      // And the other way: an OpenAI session's subagents on Anthropic.
      anthropic.reply = (_) => (200, const ['{"id":"m2"}']);
      final back = await post(
        await on('gw'),
        {
          'model': '@an/claude-haiku-4-5',
          'max_tokens': 100,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(back.status, 200);
      expect(
        (anthropic.requests.single.body! as Map)['model'],
        'claude-haiku-4-5',
      );
    });

    test('Anthropic\'s errors come back as they are; a count it has none '
        'of is estimated', () async {
      const error =
          '{"type":"error","error":{"type":"overloaded_error","message":"busy"}}';
      anthropic.reply = (_) => (529, const [error]);
      final failed = await post(
        await on('an'),
        {'model': 'claude-opus-4-5', 'messages': []},
        headers: {'x-api-key': 'tok'},
      );
      expect(failed.status, 529);
      expect(failed.text.trim(), error);
      expect(errors.last, contains('busy'));

      anthropic.reply = (_) => (404, const ['{}']);
      final counted = await post(
        await on('an', '/count_tokens'),
        {
          'model': 'claude-opus-4-5',
          'messages': [
            {'role': 'user', 'content': 'hello there'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(counted.status, 200);
      expect(anthropic.requests.last.path, '/v1/messages/count_tokens');
      expect((jsonDecode(counted.text) as Map)['input_tokens'], greaterThan(0));
    });

    test('OpenCode is told no session, nor an empty list of tools', () async {
      final opencode = ModelProxy(
        provider: (id) => ModelProvider(
          id: 'oc',
          name: 'OpenCode',
          baseUrl: 'http://opencode.ai/inference/anthropic',
          auth: ProviderAuth.apiKey,
        ),
        key: (id) async => 'sk-$id',
        findProxy: (_) => 'PROXY ${Uri.parse(anthropic.base).authority}',
        token: 'tok',
      );
      addTearDown(opencode.close);
      anthropic.reply = (_) => (200, const ['event: message_stop', '']);
      const headers = {
        'x-api-key': 'tok',
        sessionHeaderName: 's1',
        'x-session-id': 's1',
      };
      final body = {
        'model': 'deepseek-v4.1-flash',
        'messages': [],
        'tools': [],
      };
      await post(
        Uri.parse('${(await opencode.endpoint('oc')).baseUrl}/v1/messages'),
        body,
        headers: headers,
      );
      await post(await on('an'), body, headers: headers);
      final [toOpencode, toClaude] = anthropic.requests;
      expect(toOpencode.path, '/inference/anthropic/v1/messages');
      for (final name in openCodeUntold) {
        expect(toOpencode.headers.containsKey(name), isFalse, reason: name);
      }
      expect((toOpencode.body! as Map).containsKey('tools'), isFalse);
      expect(toClaude.headers[sessionHeaderName], 's1');
      expect(toClaude.headers['x-session-id'], 's1');
      expect((toClaude.body! as Map)['tools'], isEmpty);
    });

    test('Anthropic\'s API at an address of its own: the endpoint\'s query '
        'kept, tokens counted under it', () async {
      final origin = Uri.parse(anthropic.base).origin;
      claude = claude.copyWith(endpointUrl: () => '$origin/relay/msg?k=1');
      await post(
        (await on('an')).replace(query: 'beta=true'),
        {'model': 'claude-opus-4-5', 'messages': []},
        headers: {'x-api-key': 'tok'},
      );
      expect(anthropic.requests.last.path, '/relay/msg');
      expect(anthropic.requests.last.query, 'k=1&beta=true');
      expect(anthropic.requests.last.headers['x-api-key'], 'sk-an');
      await post(
        await on('an', '/count_tokens'),
        {'model': 'claude-opus-4-5', 'messages': []},
        headers: {'x-api-key': 'tok'},
      );
      expect(anthropic.requests.last.path, '/relay/msg/count_tokens');
    });

    test('a model\'s endpoint type and address apart: Anthropic\'s API '
        'spoken to at its own address', () async {
      final origin = Uri.parse(anthropic.base).origin;
      provider = provider.withModel(
        ProviderModel(
          id: 'claude-x',
          protocol: ProviderProtocol.anthropic,
          endpointUrl: '$origin/x/messages',
        ),
      );
      await post(
        await messages(),
        {'model': 'claude-x', 'messages': []},
        headers: {'authorization': 'Bearer tok'},
      );
      expect(anthropic.requests.single.path, '/x/messages');
      expect(upstream.requests, isEmpty);
    });

    test('Claude Code\'s own, or an upstream not here, is not found', () async {
      for (final model in ['@claude-code/sonnet', '@gone/x']) {
        final answer = await post(
          await on('an'),
          {'model': model, 'messages': []},
          headers: {'x-api-key': 'tok'},
        );
        expect(answer.status, 404, reason: model);
      }
      expect(anthropic.requests, isEmpty);
      expect(upstream.requests, isEmpty);
    });
  });

  group('a model at an endpoint of its own', () {
    late FakeUpstream relay;
    late ModelProxy routing;
    late ModelProvider mixed;

    setUp(() async {
      relay = await FakeUpstream.start();
      // A relay serving each API at one base URL: its GPT at Chat
      // Completions, as the upstream is set, its Claude at Messages, one
      // more at Responses. Its auth set for its Claude.
      mixed = ModelProvider(
        id: 'rl',
        name: 'Relay',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: relay.base,
        auth: ProviderAuth.apiKey,
        models: const [
          ProviderModel(id: 'gpt-5'),
          ProviderModel(
            id: 'claude-sonnet-4-5',
            protocol: ProviderProtocol.anthropic,
          ),
          ProviderModel(
            id: 'gpt-5-codex',
            protocol: ProviderProtocol.openaiResponses,
          ),
        ],
      );
      routing = ModelProxy(
        provider: (id) => {'rl': mixed, 'gw': provider}[id],
        key: (id) async => 'sk-$id',
        onError: (_, error) => errors.add(error),
        findProxy: (_) => 'DIRECT',
        token: 'tok',
      );
    });

    tearDown(() async {
      await routing.close();
      await relay.close();
    });

    Future<Uri> on(String id, [String path = '']) async =>
        Uri.parse('${(await routing.endpoint(id)).baseUrl}/v1/messages$path');

    final hi = [
      {'role': 'user', 'content': 'hi'},
    ];

    test('its Claude goes to the Messages API as it came, the key as '
        'x-api-key', () async {
      relay.reply = (_) => (200, const ['{"id":"m1"}']);
      final body = {
        'model': 'claude-sonnet-4-5',
        'max_tokens': 100,
        'output_config': {'effort': 'high'},
        'messages': hi,
      };
      final answer = await post(
        await on('rl'),
        body,
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      final sent = relay.requests.single;
      expect(sent.path, '/v1/messages');
      expect(sent.body, body);
      expect(sent.headers['x-api-key'], 'sk-rl');
      expect(sent.headers.containsKey('authorization'), isFalse);
      expect(sent.headers['anthropic-version'], '2023-06-01');

      // Its count too, at the Messages API.
      relay.reply = (_) => (200, const ['{"input_tokens":7}']);
      final counted = await post(
        await on('rl', '/count_tokens'),
        {'model': 'claude-sonnet-4-5', 'messages': hi},
        headers: {'x-api-key': 'tok'},
      );
      expect(jsonDecode(counted.text), {'input_tokens': 7});
      expect(relay.requests.last.path, '/v1/messages/count_tokens');
    });

    test('its GPT goes to Chat Completions, translated, the effort after '
        'its name, the key a bearer token', () async {
      relay.reply = (_) => (
        200,
        [
          'data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"gpt-5","choices":[{"index":0,"delta":{"role":"assistant","content":"Hi."},"finish_reason":"stop"}]}',
          '',
          'data: [DONE]',
        ],
      );
      final answer = await post(
        await on('rl'),
        {
          'model': 'gpt-5(high)',
          'max_tokens': 100,
          'stream': true,
          'messages': hi,
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      final sent = relay.requests.single;
      expect(sent.path, '/v1/chat/completions');
      expect((sent.body! as Map)['model'], 'gpt-5');
      expect((sent.body! as Map)['reasoning_effort'], 'high');
      expect(sent.headers['authorization'], 'Bearer sk-rl');
      expect(sent.headers.containsKey('x-api-key'), isFalse);
      expect(sent.headers.containsKey('anthropic-version'), isFalse);
    });

    test('one at Responses goes there', () async {
      await post(
        await on('rl'),
        {
          'model': 'gpt-5-codex(low)',
          'max_tokens': 100,
          'stream': true,
          'messages': hi,
        },
        headers: {'x-api-key': 'tok'},
      );
      final sent = relay.requests.single;
      expect(sent.path, '/v1/responses');
      expect((sent.body! as Map)['model'], 'gpt-5-codex');
      expect((sent.body! as Map)['reasoning'], containsPair('effort', 'low'));
    });

    test('picked from another upstream, at its own endpoint too', () async {
      relay.reply = (_) => (200, const ['{"id":"m2"}']);
      final answer = await post(
        await on('gw'),
        {'model': '@rl/claude-sonnet-4-5', 'max_tokens': 100, 'messages': hi},
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      final sent = relay.requests.single;
      expect(sent.path, '/v1/messages');
      expect((sent.body! as Map)['model'], 'claude-sonnet-4-5');
      expect(upstream.requests, isEmpty);
    });
  });

  group('a web search tool\'s request', () {
    late FakeUpstream anthropic;
    late HttpServer engine;
    late ModelProxy searching;
    late ModelProvider claude;
    late NativeSearchSupport support;
    final searched = <String>[];
    var engineUp = true;

    setUp(() async {
      searched.clear();
      engineUp = true;
      anthropic = await FakeUpstream.start();
      engine = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      engine.listen((request) async {
        searched.add(request.uri.queryParameters['q'] ?? '');
        if (!engineUp) {
          request.response.statusCode = 503;
        } else {
          request.response
            ..headers.contentType = ContentType.html
            ..write(
              '<div class="r"><a href="https://dart.dev/">Dart</a>'
              '<p>The language</p></div>',
            );
        }
        await request.response.close();
      });
      claude = ModelProvider(
        id: 'an',
        name: 'Relay',
        baseUrl: anthropic.base,
        auth: ProviderAuth.apiKey,
      );
      support = NativeSearchSupport();
      searching = ModelProxy(
        provider: (id) => {'gw': provider, 'an': claude}[id],
        key: (id) async => 'sk-$id',
        onError: (_, error) => errors.add(error),
        findProxy: (_) => 'DIRECT',
        webSearch: WebSearch(
          engines: [
            HtmlEngine(
              'local',
              'http://127.0.0.1:${engine.port}/search?q={query}',
              result: 'div.r',
              title: 'a',
              link: 'a',
              snippet: 'p',
            ),
          ],
        ),
        searchSupport: support,
        token: 'tok',
      );
    });

    tearDown(() async {
      await searching.close();
      await anthropic.close();
      await engine.close(force: true);
    });

    Future<ProxyAnswer> search(String id, {bool stream = true}) async => post(
      Uri.parse('${(await searching.endpoint(id)).baseUrl}/v1/messages'),
      {
        'model': id == 'gw' ? 'gpt-5' : 'glm-5',
        'stream': stream,
        'max_tokens': 100,
        'messages': [
          {
            'role': 'user',
            'content': 'Perform a web search for the query: dart 4',
          },
        ],
        'tools': [
          {'type': 'web_search_20250305', 'name': 'web_search', 'max_uses': 8},
        ],
      },
      headers: {'x-api-key': 'tok'},
    );

    /// The blocks of a streamed answer, as they started.
    List<Map<String, Object?>> blocks(ProxyAnswer answer) => [
      for (final event in answer.data)
        if (event['type'] == 'content_block_start')
          (event['content_block']! as Map).cast<String, Object?>(),
    ];

    void searchedHere(ProxyAnswer answer) {
      expect(answer.status, 200);
      final started = blocks(answer);
      expect(
        [for (final block in started) block['type']],
        ['server_tool_use', 'web_search_tool_result', 'text'],
      );
      expect(started[1]['content'], [
        {
          'type': 'web_search_result',
          'title': 'Dart',
          'url': 'https://dart.dev',
          'encrypted_content': '',
          'page_age': null,
        },
      ]);
      final text = [
        for (final event in answer.data)
          if (event case {'delta': {'type': 'text_delta', 'text': final text}})
            text,
      ].join();
      expect(text, '1. Dart\nURL: https://dart.dev\nThe language');
    }

    test('OpenAI\'s chat has no such tool: searched here, the upstream not '
        'asked', () async {
      searchedHere(await search('gw'));
      expect(upstream.requests, isEmpty);
      expect(searched, ['dart 4']);

      final whole = await search('gw', stream: false);
      expect(whole.status, 200);
      final message = jsonDecode(whole.text) as Map;
      expect(
        [for (final block in message['content'] as List) block['type']],
        ['server_tool_use', 'web_search_tool_result', 'text'],
      );
      expect(upstream.requests, isEmpty);
    });

    test('nothing found: the tool\'s error, not the API\'s', () async {
      engineUp = false;
      final answer = await search('gw');
      expect(answer.status, 200);
      expect(blocks(answer)[1]['content'], {
        'type': 'web_search_tool_result_error',
        'error_code': 'unavailable',
        'message': startsWith('Web search found nothing'),
      });
    });

    test('a model that refuses the tool: searched here, and known for next '
        'time', () async {
      anthropic.reply = (_) => (
        400,
        const [
          '{"type":"error","error":{"type":"invalid_request_error",'
              '"message":"tools.0: unknown tool type web_search_20250305"}}',
        ],
      );
      searchedHere(await search('an'));
      expect(anthropic.requests, hasLength(1));
      expect(support.lookup('an', 'anthropic', 'glm-5'), isFalse);
      // Not the provider's fault.
      expect(errors, isEmpty);

      searchedHere(await search('an'));
      expect(anthropic.requests, hasLength(1));
    });

    test(
      'a model that answers without searching: searched here, and known',
      () async {
        anthropic.reply = (_) => (
          200,
          const [
            'event: message_start',
            'data: {"type":"message_start","message":{"id":"m1"}}',
            '',
            'event: content_block_start',
            'data: {"type":"content_block_start","index":0,'
                '"content_block":{"type":"text","text":""}}',
            '',
            'event: message_stop',
            'data: {"type":"message_stop"}',
            '',
          ],
        );
        searchedHere(await search('an'));
        expect(support.lookup('an', 'anthropic', 'glm-5'), isFalse);
      },
    );

    test('a model that searches: its answer as it came, and known to; then '
        'passed as it streams', () async {
      const events = [
        'event: message_start',
        'data: {"type":"message_start","message":{"id":"m1"}}',
        '',
        'event: content_block_start',
        'data: {"type":"content_block_start","index":0,'
            '"content_block":{"type":"server_tool_use","id":"s1",'
            '"name":"web_search","input":{}}}',
        '',
        'event: content_block_start',
        'data: {"type":"content_block_start","index":1,'
            '"content_block":{"type":"web_search_tool_result",'
            '"tool_use_id":"s1","content":[{"type":"web_search_result",'
            '"title":"Native","url":"https://native.test"}]}}',
        '',
        'event: message_stop',
        'data: {"type":"message_stop"}',
        '',
      ];
      anthropic.reply = (_) => (200, events);
      final first = await search('an');
      expect(first.text, '${events.join('\n')}\n');
      expect(support.lookup('an', 'anthropic', 'glm-5'), isTrue);
      final second = await search('an');
      expect(second.text, '${events.join('\n')}\n');
      expect(anthropic.requests, hasLength(2));
      expect(searched, isEmpty);
    });

    test('a search that failed upstream (a limit): searched here, nothing '
        'known of the model', () async {
      anthropic.reply = (_) => (
        429,
        const [
          '{"type":"error","error":{"type":"rate_limit_error",'
              '"message":"too many tool requests"}}',
        ],
      );
      searchedHere(await search('an'));
      expect(support.lookup('an', 'anthropic', 'glm-5'), isNull);
      searchedHere(await search('an'));
      expect(anthropic.requests, hasLength(2));
    });

    test('a model known to search, refused this time: searched here, still '
        'known to', () async {
      support.record('an', 'anthropic', 'glm-5', true);
      anthropic.reply = (_) => (400, const ['{"error":"web_search busy"}']);
      searchedHere(await search('an'));
      expect(support.lookup('an', 'anthropic', 'glm-5'), isTrue);
    });

    test('Responses that refuse the tool: searched here, and known', () async {
      provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
      upstream.reply = (_) => (
        400,
        const ['{"error":{"message":"Tool type web_search is not supported"}}'],
      );
      searchedHere(await search('gw'));
      expect(support.lookup('gw', 'openaiResponses', 'gpt-5'), isFalse);
      searchedHere(await search('gw'));
      expect(upstream.requests, hasLength(1));
    });
  });

  group('Gemini-compatible protocol', () {
    late FakeUpstream geminiUpstream;
    late ModelProvider geminiProvider;
    late ModelProvider mixedRelay;
    late ModelProxy geminiProxy;
    late List<String?> geminiErrors;
    late NativeSearchSupport geminiSearchSupport;
    late HttpServer searchEngine;
    late List<String> localSearches;

    setUp(() async {
      geminiErrors = [];
      localSearches = [];
      geminiSearchSupport = NativeSearchSupport();
      searchEngine = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      searchEngine.listen((request) async {
        final query = request.uri.queryParameters['q'] ?? '';
        localSearches.add(query);
        request.response
          ..headers.contentType = ContentType.html
          ..write(
            '<div class="r"><a href="https://local.test/$query">Local</a>'
            '<p>snippet</p></div>',
          );
        await request.response.close();
      });
      geminiUpstream = await FakeUpstream.start();
      final bareHost = 'http://127.0.0.1:${geminiUpstream._server.port}';
      geminiProvider = ModelProvider(
        id: 'gm',
        name: 'Gemini',
        protocol: ProviderProtocol.gemini,
        baseUrl: bareHost,
        models: const [
          ProviderModel(id: 'gemini-3-flash'),
          ProviderModel(id: 'gemini-capped', maxOutputTokens: 2048),
          ProviderModel(id: 'example/model-demo'),
          ProviderModel(id: 'custom-json', endpointUrl: ''),
        ],
      );
      mixedRelay = ModelProvider(
        id: 'mix',
        name: 'Mixed Relay',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: bareHost,
        models: [
          const ProviderModel(id: 'gpt-5'),
          const ProviderModel(
            id: 'gemini-4-carbon',
            protocol: ProviderProtocol.gemini,
          ),
          ProviderModel(
            id: 'gemini-custom',
            protocol: ProviderProtocol.gemini,
            endpointUrl:
                '$bareHost/alt/v1beta/models/gemini-custom:generateContent',
          ),
        ],
      );
      geminiProxy = ModelProxy(
        provider: (id) => {'gm': geminiProvider, 'mix': mixedRelay}[id],
        key: (id) async => 'gkey-$id',
        onError: (_, error) => geminiErrors.add(error),
        findProxy: (_) => 'DIRECT',
        token: 'tok',
        searchSupport: geminiSearchSupport,
        webSearch: WebSearch(
          engines: [
            HtmlEngine(
              'local',
              'http://127.0.0.1:${searchEngine.port}/search?q={query}',
              result: 'div.r',
              title: 'a',
              link: 'a',
              snippet: 'p',
            ),
          ],
        ),
      );
    });

    tearDown(() async {
      await geminiProxy.close();
      await geminiUpstream.close();
      await searchEngine.close(force: true);
    });

    Future<Uri> urlFor(String id) async =>
        Uri.parse('${(await geminiProxy.endpoint(id)).baseUrl}/v1/messages');

    test('streams from /v1beta/models/{model}:streamGenerateContent?alt=sse '
        'with x-goog-api-key and no envelope', () async {
      geminiUpstream.reply = (_) => (
        200,
        [
          'data: {"responseId":"g1","candidates":[{"content":{"parts":[{"thought":true,"text":"think"},{"text":"Hi "}]}}]}',
          '',
          'data: {"candidates":[{"content":{"parts":[{"text":"there"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":5,"thoughtsTokenCount":3}}',
        ],
      );
      final answer = await post(
        await urlFor('gm'),
        {
          'model': 'gemini-3-flash(medium)',
          'max_tokens': 256,
          'stream': true,
          'system': 'Be concise.',
          'messages': [
            {'role': 'user', 'content': 'hello'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(answer.status, 200);
      final sent = geminiUpstream.requests.single;
      expect(sent.path, '/v1beta/models/gemini-3-flash:streamGenerateContent');
      expect(sent.query, 'alt=sse');
      expect(sent.headers['x-goog-api-key'], 'gkey-gm');
      expect(sent.headers.containsKey('authorization'), isFalse);
      expect(sent.headers.containsKey('anthropic-version'), isFalse);
      final body = sent.body! as Map;
      expect(body.containsKey('model'), isFalse);
      expect(body.containsKey('stream'), isFalse);
      expect(body['systemInstruction'], {
        'parts': [
          {'text': 'Be concise.'},
        ],
      });
      expect(body['generationConfig'], {
        'maxOutputTokens': 256,
        'thinkingConfig': {'includeThoughts': true, 'thinkingLevel': 'medium'},
      });

      final deltas = [
        for (final event in answer.data)
          if (event['type'] == 'content_block_delta') event['delta'],
      ];
      expect(deltas, [
        {'type': 'thinking_delta', 'thinking': 'think'},
        {'type': 'text_delta', 'text': 'Hi '},
        {'type': 'text_delta', 'text': 'there'},
      ]);
      expect(geminiErrors, [null]);
    });

    test('preserves slash in namespaced model IDs and round-trips '
        'thoughtSignature across tool turns', () async {
      geminiUpstream.reply = (_) => (
        200,
        [
          'data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"Read","id":"fc1","args":{"path":"a.dart"}},"thoughtSignature":"sig-roundtrip"}]},"finishReason":"STOP"}]}',
        ],
      );
      final first = await post(
        await urlFor('gm'),
        {
          'model': 'example/model-demo',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'read a'},
          ],
          'tools': [
            {
              'name': 'Read',
              'input_schema': {'type': 'object'},
            },
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(first.status, 200);
      expect(
        geminiUpstream.requests.single.path,
        '/v1beta/models/example/model-demo:streamGenerateContent',
      );
      final firstMsg = jsonDecode(first.text) as Map;
      final toolBlock = (firstMsg['content'] as List).single as Map;
      expect(toolBlock['type'], 'tool_use');
      expect(toolBlock['name'], 'Read');
      final signedId = toolBlock['id'] as String;

      geminiUpstream.reply = (_) => (
        200,
        [
          'data: {"candidates":[{"content":{"parts":[{"text":"Done"}]},"finishReason":"STOP"}]}',
        ],
      );
      final second = await post(
        await urlFor('gm'),
        {
          'model': 'example/model-demo',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'read a'},
            {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': signedId,
                  'name': 'Read',
                  'input': {'path': 'a.dart'},
                },
              ],
            },
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': signedId,
                  'content': 'file text',
                },
              ],
            },
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(second.status, 200);
      final secondBody = geminiUpstream.requests.last.body! as Map;
      final contents = secondBody['contents'] as List;
      final modelPart = ((contents[1] as Map)['parts'] as List).single as Map;
      expect(modelPart['thoughtSignature'], 'sig-roundtrip');
      expect((modelPart['functionCall'] as Map)['id'], 'fc1');
      final userPart = ((contents[2] as Map)['parts'] as List).single as Map;
      expect(userPart['functionResponse'], {
        'name': 'Read',
        'id': 'fc1',
        'response': {'output': 'file text'},
      });
    });

    test('routes a per-model Gemini override on an OpenAI relay and handles '
        'non-SSE JSON generateContent endpoints', () async {
      geminiUpstream.reply = (_) => (
        200,
        [
          'data: {"candidates":[{"content":{"parts":[{"text":"from gemini"}]},"finishReason":"STOP"}]}',
        ],
      );
      final overrideAns = await post(
        await urlFor('mix'),
        {
          'model': 'gemini-4-carbon(xhigh)',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(overrideAns.status, 200);
      final firstSent = geminiUpstream.requests.single;
      expect(
        firstSent.path,
        '/v1beta/models/gemini-4-carbon:streamGenerateContent',
      );
      expect(firstSent.headers['x-goog-api-key'], 'gkey-mix');
      expect(firstSent.headers.containsKey('authorization'), isFalse);
      expect(
        ((firstSent.body! as Map)['generationConfig'] as Map)['thinkingConfig'],
        {'includeThoughts': true, 'thinkingLevel': 'xhigh'},
      );

      // Explicit non-stream :generateContent custom endpoint returns JSON.
      geminiUpstream.reply = (_) => (
        200,
        [
          '{"candidates":[{"content":{"parts":[{"text":"plain json"}]},"finishReason":"STOP"}]}',
        ],
      );
      final customAns = await post(
        await urlFor('mix'),
        {
          'model': 'gemini-custom',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(customAns.status, 200);
      expect(
        geminiUpstream.requests.last.path,
        '/alt/v1beta/models/gemini-custom:generateContent',
      );
      expect(((jsonDecode(customAns.text) as Map)['content'] as List).single, {
        'type': 'text',
        'text': 'plain json',
      });
    });

    test('surfaces array-wrapped Gemini error responses and falls back '
        'web_search when refused', () async {
      geminiUpstream.reply = (_) =>
          (400, ['[{"error":{"code":400,"message":"Invalid argument"}}]', '']);
      final err = await post(
        await urlFor('gm'),
        {
          'model': 'gemini-3-flash',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(err.status, 400);
      expect(
        ((jsonDecode(err.text) as Map)['error'] as Map)['message'],
        'HTTP 400: Invalid argument',
      );

      geminiUpstream.reply = (_) =>
          (400, ['{"error":{"message":"googleSearch is not enabled"}}']);
      final searched = await post(
        await urlFor('gm'),
        {
          'model': 'gemini-3-flash',
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'search dart'},
          ],
          'tools': [
            {'type': 'web_search_20250305', 'name': 'web_search'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(searched.status, 200);
      expect(localSearches, ['search dart']);
      expect(
        geminiSearchSupport.lookup('gm', 'gemini', 'gemini-3-flash'),
        isFalse,
      );
    });

    test('caps generationConfig.maxOutputTokens to model maxOutputTokens '
        'while leaving smaller requests untouched', () async {
      geminiUpstream.reply = (_) => (
        200,
        [
          'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}',
          '',
        ],
      );
      final capped = await post(
        await urlFor('gm'),
        {
          'model': 'gemini-capped',
          'max_tokens': 64000,
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(capped.status, 200);
      expect(
        ((geminiUpstream.requests.last.body! as Map)['generationConfig']
            as Map)['maxOutputTokens'],
        2048,
      );

      final small = await post(
        await urlFor('gm'),
        {
          'model': 'gemini-capped',
          'max_tokens': 256,
          'stream': true,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(small.status, 200);
      expect(
        ((geminiUpstream.requests.last.body! as Map)['generationConfig']
            as Map)['maxOutputTokens'],
        256,
      );
    });
  });

  group('off-thread translation offload', () {
    late FakeUpstream offloadUpstream;
    late ModelProxy offloadProxy;
    late ModelProvider chatProvider;
    late ModelProvider responsesProvider;

    setUp(() async {
      offloadUpstream = await FakeUpstream.start();
      chatProvider = ModelProvider(
        id: 'chat',
        name: 'Chat',
        protocol: ProviderProtocol.openaiChat,
        baseUrl: offloadUpstream.base,
        models: const [ProviderModel(id: 'gpt-5')],
      );
      responsesProvider = ModelProvider(
        id: 'resp',
        name: 'Responses',
        protocol: ProviderProtocol.openaiResponses,
        baseUrl: offloadUpstream.base,
        models: const [ProviderModel(id: 'gpt-5')],
      );
      offloadProxy = ModelProxy(
        provider: (id) => switch (id) {
          'chat' => chatProvider,
          'resp' => responsesProvider,
          _ => null,
        },
        key: (_) async => 'sk-test',
        token: 'tok',
      );
    });

    tearDown(() async {
      await offloadProxy.close();
      await offloadUpstream.close();
    });

    Future<Uri> urlFor(String id) async =>
        Uri.parse('${(await offloadProxy.endpoint(id)).baseUrl}/v1/messages');

    test('offloads large OpenAI Chat and Responses request translation + '
        'encoding while keeping small requests inline', () async {
      offloadUpstream.reply = (_) => (
        200,
        [
          jsonEncode({
            'id': 'chatcmpl-1',
            'model': 'gpt-5',
            'choices': [
              {
                'index': 0,
                'message': {'role': 'assistant', 'content': 'short reply'},
                'finish_reason': 'stop',
              },
            ],
            'usage': {'prompt_tokens': 10, 'completion_tokens': 3},
          }),
        ],
      );

      final chatUrl = await urlFor('chat');
      final smallRes = await post(
        chatUrl,
        {
          'model': 'gpt-5',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': 'hello'},
          ],
          'tools': tools,
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(smallRes.status, 200);
      expect(offloadProxy.offThreadTranslationCountForTesting, 0);

      // Exceed offThreadThresholdBytes (64 KiB) to trigger Isolate.run for
      // decode + translate + encode and non-stream response translation.
      final largeText = 'x' * (ModelProxy.offThreadThresholdBytes + 8192);
      final largeRes = await post(
        chatUrl,
        {
          'model': 'gpt-5(high)',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': largeText},
          ],
          'tools': tools,
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(largeRes.status, 200);
      expect(
        offloadProxy.offThreadTranslationCountForTesting,
        greaterThanOrEqualTo(2),
      );
      final sentChat = offloadUpstream.requests.last.body! as Map;
      expect(sentChat['model'], 'gpt-5');
      expect(sentChat['reasoning_effort'], 'high');
      final sentMessages = sentChat['messages'] as List;
      expect((sentMessages.last as Map)['content'], largeText);
      final decodedAnswer = jsonDecode(largeRes.text) as Map;
      expect(
        ((decodedAnswer['content'] as List).first as Map)['text'],
        'short reply',
      );

      // Large OpenAI Responses request + large non-stream response.
      final bigReplyText = 'r' * (ModelProxy.offThreadThresholdBytes + 4096);
      offloadUpstream.reply = (_) => (
        200,
        [
          'data: ${jsonEncode({
            'type': 'response.completed',
            'response': {
              'id': 'resp_1',
              'model': 'gpt-5',
              'status': 'completed',
              'output': [
                {
                  'type': 'message',
                  'role': 'assistant',
                  'content': [
                    {'type': 'output_text', 'text': bigReplyText},
                  ],
                },
              ],
              'usage': {'input_tokens': 20, 'output_tokens': 500},
            },
          })}',
          '',
        ],
      );
      final beforeResponses = offloadProxy.offThreadTranslationCountForTesting;
      final respRes = await post(
        await urlFor('resp'),
        {
          'model': 'gpt-5(medium)',
          'stream': false,
          'messages': [
            {'role': 'user', 'content': largeText},
          ],
          'tools': tools,
        },
        headers: {'x-api-key': 'tok'},
      );
      expect(respRes.status, 200);
      expect(
        offloadProxy.offThreadTranslationCountForTesting - beforeResponses,
        greaterThanOrEqualTo(2),
      );
      final sentResp = offloadUpstream.requests.last.body! as Map;
      expect(sentResp['model'], 'gpt-5');
      expect((sentResp['reasoning'] as Map)['effort'], 'medium');
      final decodedResp = jsonDecode(respRes.text) as Map;
      expect(
        ((decodedResp['content'] as List).first as Map)['text'],
        bigReplyText,
      );
    });

    test('handles 5 concurrent large requests off-thread without slot '
        'cross-talk', () async {
      offloadUpstream.reply = (body) {
        final messages = (body! as Map)['messages'] as List;
        final content = (messages.last as Map)['content'] as String;
        final tag = content.substring(0, 12);
        return (
          200,
          [
            jsonEncode({
              'id': 'chatcmpl-$tag',
              'model': 'gpt-5',
              'choices': [
                {
                  'index': 0,
                  'message': {'role': 'assistant', 'content': 'ack:$tag'},
                  'finish_reason': 'stop',
                },
              ],
              'usage': {'prompt_tokens': 5, 'completion_tokens': 2},
            }),
          ],
        );
      };

      final chatUrl = await urlFor('chat');
      final padding = 'p' * (ModelProxy.offThreadThresholdBytes + 4096);
      final answers = await Future.wait([
        for (var i = 0; i < 5; i++)
          post(
            chatUrl,
            {
              'model': 'gpt-5',
              'stream': false,
              'messages': [
                {'role': 'user', 'content': 'req-tag-000$i:$padding'},
              ],
            },
            headers: {'x-api-key': 'tok'},
          ),
      ]);

      for (var i = 0; i < 5; i++) {
        expect(answers[i].status, 200);
        final decoded = jsonDecode(answers[i].text) as Map;
        expect(
          ((decoded['content'] as List).first as Map)['text'],
          'ack:req-tag-000$i',
        );
      }
      expect(
        offloadProxy.offThreadTranslationCountForTesting,
        greaterThanOrEqualTo(5),
      );
    });
  });

  group('defer_loading and tool_reference end-to-end', () {
    const longDeferredOne =
        'mcp__very_long_server_one_name_exceeding_sixty_four_characters__search';
    const longDeferredTwo =
        'mcp__very_long_server_two_name_exceeding_sixty_four_characters__search';

    List<Map<String, Object?>> deferredToolSet() => [
      {
        'name': 'DeferredToolPlaceholder',
        'input_schema': {'type': 'object'},
      },
      {
        'name': 'ToolSearch',
        'description': 'Search deferred tools',
        'input_schema': {
          'type': 'object',
          'properties': {
            'query': {'type': 'string'},
          },
        },
      },
      {
        'name': longDeferredOne,
        'description': 'First deferred tool',
        'defer_loading': true,
        'input_schema': {
          'type': 'object',
          'properties': {
            'q': {'type': 'string'},
          },
        },
      },
      {
        'name': longDeferredTwo,
        'description': 'Second deferred tool',
        'defer_loading': true,
        'input_schema': {
          'type': 'object',
          'properties': {
            'q': {'type': 'string'},
          },
        },
      },
    ];

    test('Responses omits inactive deferred tools on turn 1, activates via '
        'tool_reference on turn 2, and reverse-maps >64-char tool calls', () async {
      provider = provider.copyWith(protocol: ProviderProtocol.openaiResponses);
      upstream.reply = (_) => (
        200,
        [
          'data: {"type":"response.created","response":{"id":"resp_1","model":"gpt-5"}}',
          'data: {"type":"response.output_item.added","item":{"type":"function_call","call_id":"call_s1","name":"ToolSearch"},"output_index":0}',
          'data: {"type":"response.function_call_arguments.delta","delta":"{\\"query\\":\\"two\\"}","output_index":0}',
          'data: {"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_s1","name":"ToolSearch","arguments":"{\\"query\\":\\"two\\"}"},"output_index":0}',
          'data: {"type":"response.completed","response":{"usage":{"input_tokens":5,"output_tokens":4}}}',
        ],
      );

      final turn1 = await post(
        await messages(),
        {
          'model': 'gpt-5(low)',
          'stream': true,
          'tools': deferredToolSet(),
          'messages': [
            {'role': 'user', 'content': 'use second tool'},
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      expect(turn1.status, 200);
      final sent1 = upstream.requests.single.body! as Map;
      final tools1 = (sent1['tools'] as List).cast<Map>();
      expect([for (final t in tools1) t['name']], ['ToolSearch']);

      // Turn 2: ToolSearch returned tool_reference for longDeferredTwo;
      // upstream calls the shortened name and proxy restores longDeferredTwo.
      upstream.reply = (body) {
        final sentTools = ((body! as Map)['tools'] as List).cast<Map>();
        final shortName = sentTools[1]['name'] as String;
        return (
          200,
          [
            'data: {"type":"response.created","response":{"id":"resp_2","model":"gpt-5"}}',
            'data: ${jsonEncode({
              'type': 'response.output_item.added',
              'item': {'type': 'function_call', 'call_id': 'call_d2', 'name': shortName},
              'output_index': 0,
            })}',
            'data: {"type":"response.function_call_arguments.delta","delta":"{\\"q\\":\\"ok\\"}","output_index":0}',
            'data: ${jsonEncode({
              'type': 'response.output_item.done',
              'item': {'type': 'function_call', 'call_id': 'call_d2', 'name': shortName, 'arguments': '{"q":"ok"}'},
              'output_index': 0,
            })}',
            'data: {"type":"response.completed","response":{"usage":{"input_tokens":8,"output_tokens":4}}}',
          ],
        );
      };

      final turn2 = await post(
        await messages(),
        {
          'model': 'gpt-5(low)',
          'stream': true,
          'tools': deferredToolSet(),
          'messages': [
            {'role': 'user', 'content': 'use second tool'},
            {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'call_s1',
                  'name': 'ToolSearch',
                  'input': {'query': 'two'},
                },
              ],
            },
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 'call_s1',
                  'content': [
                    {'type': 'tool_reference', 'tool_name': longDeferredTwo},
                  ],
                },
              ],
            },
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      expect(turn2.status, 200);
      final sent2 = upstream.requests.last.body! as Map;
      final tools2 = (sent2['tools'] as List).cast<Map>();
      expect(tools2, hasLength(2));
      expect(tools2[0]['name'], 'ToolSearch');
      final shortTwo = tools2[1]['name'] as String;
      expect(shortTwo.length, lessThanOrEqualTo(64));
      expect(shortTwo, isNot(longDeferredTwo));
      final callOut = (sent2['input'] as List).cast<Map>().firstWhere(
        (i) => i['type'] == 'function_call_output',
      );
      expect(callOut['output'], [
        {'type': 'input_text', 'text': 'Tool loaded: $shortTwo'},
      ]);

      final starts = [
        for (final e in turn2.data)
          if (e['type'] == 'content_block_start') e['content_block']! as Map,
      ];
      expect(starts.single['name'], longDeferredTwo);
    });

    test('OpenAI Chat omits inactive deferred tools and translates '
        'tool_reference cleanly across turns', () async {
      upstream.reply = (_) => (
        200,
        [
          jsonEncode({
            'id': 'c1',
            'model': 'gpt-5',
            'choices': [
              {
                'index': 0,
                'message': {'role': 'assistant', 'content': 'ok'},
                'finish_reason': 'stop',
              },
            ],
            'usage': {'prompt_tokens': 5, 'completion_tokens': 2},
          }),
        ],
      );

      final turn1 = await post(
        await messages(),
        {
          'model': 'gpt-5',
          'stream': false,
          'tools': deferredToolSet(),
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      expect(turn1.status, 200);
      final tools1 = ((upstream.requests.single.body! as Map)['tools'] as List)
          .cast<Map>();
      expect(
        [for (final t in tools1) (t['function'] as Map)['name']],
        ['ToolSearch'],
      );

      final turn2 = await post(
        await messages(),
        {
          'model': 'gpt-5',
          'stream': false,
          'tools': deferredToolSet(),
          'messages': [
            {'role': 'user', 'content': 'hi'},
            {
              'role': 'assistant',
              'content': [
                {
                  'type': 'tool_use',
                  'id': 's1',
                  'name': 'ToolSearch',
                  'input': {},
                },
              ],
            },
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 's1',
                  'content': [
                    {'type': 'tool_reference', 'tool_name': longDeferredTwo},
                  ],
                },
              ],
            },
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      expect(turn2.status, 200);
      final sent2 = upstream.requests.last.body! as Map;
      final tools2 = (sent2['tools'] as List).cast<Map>();
      expect(
        [for (final t in tools2) (t['function'] as Map)['name']],
        ['ToolSearch', longDeferredTwo],
      );
      final toolMsg = (sent2['messages'] as List).cast<Map>().firstWhere(
        (m) => m['role'] == 'tool',
      );
      expect(toolMsg['content'], 'Tool loaded: $longDeferredTwo');
    });

    test(
      'Gemini omits inactive deferred tools, activates via tool_reference, '
      'and reverse-maps >64-char tool calls back to original Claude name',
      () async {
        provider = provider.copyWith(
          protocol: ProviderProtocol.gemini,
          baseUrl: '${Uri.parse(upstream.base).origin}/v1beta',
          models: const [ProviderModel(id: 'gemini-3-pro')],
        );
        upstream.reply = (body) {
          final decls =
              ((((body! as Map)['tools'] as List).first
                      as Map)['functionDeclarations']
                  as List);
          final calledName = (decls.last as Map)['name'] as String;
          return (
            200,
            [
              'data: ${jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'functionCall': {
                            'name': calledName,
                            'id': 'fc_d2',
                            'args': {'q': 'hello'},
                          },
                        },
                      ],
                    },
                    'finishReason': 'STOP',
                  },
                ],
              })}',
            ],
          );
        };

        final turn1 = await post(
          await messages(),
          {
            'model': 'gemini-3-pro',
            'stream': false,
            'tools': deferredToolSet(),
            'messages': [
              {'role': 'user', 'content': 'find'},
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        expect(turn1.status, 200);
        final decls1 =
            ((((upstream.requests.single.body! as Map)['tools'] as List).first
                    as Map)['functionDeclarations']
                as List);
        expect([for (final d in decls1) (d as Map)['name']], ['ToolSearch']);

        final turn2 = await post(
          await messages(),
          {
            'model': 'gemini-3-pro',
            'stream': false,
            'tools': deferredToolSet(),
            'messages': [
              {'role': 'user', 'content': 'find'},
              {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'fc_s1',
                    'name': 'ToolSearch',
                    'input': {'query': 'two'},
                  },
                ],
              },
              {
                'role': 'user',
                'content': [
                  {
                    'type': 'tool_result',
                    'tool_use_id': 'fc_s1',
                    'content': [
                      {'type': 'tool_reference', 'tool_name': longDeferredTwo},
                    ],
                  },
                ],
              },
            ],
          },
          headers: {'authorization': 'Bearer tok'},
        );
        expect(turn2.status, 200);
        final sent2 = upstream.requests.last.body! as Map;
        final decls2 =
            (((sent2['tools'] as List).first as Map)['functionDeclarations']
                as List);
        expect(decls2, hasLength(2));
        final shortTwo = (decls2[1] as Map)['name'] as String;
        expect(shortTwo.length, lessThanOrEqualTo(64));
        expect(shortTwo, isNot(longDeferredTwo));
        final contents2 = sent2['contents'] as List;
        final fnResp =
            (((contents2[2] as Map)['parts'] as List).single
                    as Map)['functionResponse']
                as Map;
        expect(fnResp['response'], {'output': 'Tool loaded: $shortTwo'});

        final reply = jsonDecode(turn2.text) as Map;
        final block = (reply['content'] as List).single as Map;
        expect(block['type'], 'tool_use');
        expect(block['name'], longDeferredTwo);
      },
    );

    test('count_tokens excludes inactive deferred tools from estimate and '
        'includes them once activated', () async {
      final hugeSchema = {
        'type': 'object',
        'properties': {
          for (var i = 0; i < 40; i++)
            'param_$i': {
              'type': 'string',
              'description': 'Detailed parameter documentation number $i ' * 4,
            },
        },
      };
      final tools = [
        {
          'name': 'ToolSearch',
          'description': 'Search tools',
          'input_schema': {'type': 'object'},
        },
        {
          'name': 'mcp__huge_deferred',
          'description': 'Huge deferred tool',
          'defer_loading': true,
          'input_schema': hugeSchema,
        },
      ];

      final inactiveRes = await post(
        await messages('/count_tokens'),
        {
          'model': 'gpt-5',
          'tools': tools,
          'messages': [
            {'role': 'user', 'content': 'hello'},
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );
      final activeRes = await post(
        await messages('/count_tokens'),
        {
          'model': 'gpt-5',
          'tools': tools,
          'messages': [
            {'role': 'user', 'content': 'hello'},
            {
              'role': 'user',
              'content': [
                {
                  'type': 'tool_result',
                  'tool_use_id': 's1',
                  'content': [
                    {
                      'type': 'tool_reference',
                      'tool_name': 'mcp__huge_deferred',
                    },
                  ],
                },
              ],
            },
          ],
        },
        headers: {'authorization': 'Bearer tok'},
      );

      final inactiveTokens =
          (jsonDecode(inactiveRes.text) as Map)['input_tokens'] as int;
      final activeTokens =
          (jsonDecode(activeRes.text) as Map)['input_tokens'] as int;
      expect(activeTokens - inactiveTokens, greaterThan(500));
    });
  });
}
