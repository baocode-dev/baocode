import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/engine/toolbox.dart';
import 'package:bao_agent/src/engine/transcript.dart';
import 'package:bao_agent/src/mcp/transports.dart';
import 'package:bao_agent/src/prompts/system_prompt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

/// Configurable local HTTP MCP server for deferred tool loading tests.
class _DynamicMcpServer {
  _DynamicMcpServer._(this._http, this.servers);

  static Future<_DynamicMcpServer> start(
    Map<String, _ServerSpec> servers,
  ) async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final instance = _DynamicMcpServer._(http, servers);
    http.listen(instance._handle);
    return instance;
  }

  final HttpServer _http;
  final Map<String, _ServerSpec> servers;
  final List<({String server, String tool, Map<String, Object?> arguments})>
  calls = [];

  int get port => _http.port;

  String urlFor(String name) => 'http://127.0.0.1:$port/$name';

  Map<String, Object?> flagConfig() => {
    'mcpServers': {
      for (final name in servers.keys)
        name: {'type': 'http', 'url': urlFor(name)},
    },
  };

  Future<void> close() => _http.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final name = request.uri.pathSegments.isEmpty
        ? ''
        : request.uri.pathSegments.first;
    final spec = servers[name];
    if (spec == null) {
      response.statusCode = 404;
      await response.close();
      return;
    }
    final body = jsonDecode(await utf8.decodeStream(request)) as Map;
    final id = body['id'];
    if (id == null) {
      response.statusCode = 202;
      await response.close();
      return;
    }
    final method = body['method'] as String?;
    switch (method) {
      case 'initialize':
        return _json(response, id, {
          'protocolVersion': mcpProtocolVersion,
          'capabilities': {
            'tools': {'listChanged': true},
            if (spec.resources.isNotEmpty)
              'resources': const <String, Object?>{},
          },
          'serverInfo': {'name': name, 'version': '1.0'},
          if (spec.instructions != null) 'instructions': spec.instructions,
        });
      case 'tools/list':
        return _json(response, id, {'tools': spec.tools});
      case 'resources/list':
        return _json(response, id, {'resources': spec.resources});
      case 'tools/call':
        final params = (body['params'] as Map).cast<String, Object?>();
        final tool = '${params['name']}';
        final args =
            (params['arguments'] as Map?)?.cast<String, Object?>() ?? const {};
        calls.add((server: name, tool: tool, arguments: args));
        if (spec.onCallNotifyListChanged) {
          spec.onCallNotifyListChanged = false;
          spec.onMutateOnCall?.call(spec);
          response.headers.contentType = ContentType('text', 'event-stream');
          response.bufferOutput = false;
          response.write(
            'data: ${jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/tools/list_changed'})}\n\n',
          );
          final result = {
            'content': [
              {'type': 'text', 'text': '$name.$tool(${jsonEncode(args)})'},
            ],
          };
          response.write(
            'data: ${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})}\n\n',
          );
          await response.close();
          return;
        }
        return _json(response, id, {
          'content': [
            {'type': 'text', 'text': '$name.$tool(${jsonEncode(args)})'},
          ],
        });
      default:
        return _json(response, id, const <String, Object?>{});
    }
  }

  Future<void> _json(HttpResponse response, Object id, Object result) async {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    await response.close();
  }
}

class _ServerSpec {
  _ServerSpec({
    required this.tools,
    this.resources = const [],
    this.instructions,
    this.onCallNotifyListChanged = false,
    this.onMutateOnCall,
  });

  List<Map<String, Object?>> tools;
  List<Map<String, Object?>> resources;
  String? instructions;
  bool onCallNotifyListChanged;
  void Function(_ServerSpec spec)? onMutateOnCall;
}

class _MemoryMcpTransport extends McpTransport {
  _MemoryMcpTransport(this._handler);

  final FutureOr<Map<String, Object?>?> Function(Map<String, Object?> msg)
  _handler;
  final _controller = StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> send(Map<String, Object?> message) async {
    final reply = await _handler(message);
    if (reply != null && !_controller.isClosed) {
      scheduleMicrotask(() {
        if (!_controller.isClosed) _controller.add(reply);
      });
    }
  }

  @override
  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }
}

Map<String, Object?> _toolDef(
  String name, {
  String? description,
  Map<String, Object?>? inputSchema,
  bool alwaysLoad = false,
  bool readOnly = false,
}) => {
  'name': name,
  'description': description ?? 'Tool $name',
  'inputSchema':
      inputSchema ??
      {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': 'Query input'},
        },
      },
  if (alwaysLoad) '_meta': {'anthropic/alwaysLoad': true},
  if (readOnly) 'annotations': {'readOnlyHint': true},
};

List<String> _toolNames(ModelRequest req) => [
  for (final t in (req.body['tools'] as List? ?? const []))
    '${(t as Map)['name']}',
];

String _firstMessageText(ModelRequest req) {
  final messages = req.body['messages'] as List;
  final first = (messages.first as Map).cast<String, Object?>();
  final content = first['content'];
  if (content is List) {
    final stripped = [
      for (final raw in content)
        if (raw is Map)
          {
            for (final MapEntry(:key, :value) in raw.entries)
              if (key != 'cache_control') '$key': value,
          }
        else
          raw,
    ];
    return jsonEncode({...first, 'content': stripped});
  }
  return jsonEncode(first);
}

void main() {
  group('ToolSearchPolicy parsing and threshold gating', () {
    test('parses false/0, true/1, auto, auto:N, and invalid fallbacks', () {
      expect(ToolSearchPolicy.parse('false').mode, ToolSearchMode.disabled);
      expect(ToolSearchPolicy.parse('0').mode, ToolSearchMode.disabled);
      expect(ToolSearchPolicy.parse('OFF').mode, ToolSearchMode.disabled);

      expect(ToolSearchPolicy.parse('true').mode, ToolSearchMode.forced);
      expect(ToolSearchPolicy.parse('1').mode, ToolSearchMode.forced);
      expect(ToolSearchPolicy.parse('on').mode, ToolSearchMode.forced);

      final def = ToolSearchPolicy.parse(null);
      expect(def.mode, ToolSearchMode.auto);
      expect(def.autoPercent, 10.0);

      final auto5 = ToolSearchPolicy.parse('auto:5');
      expect(auto5.mode, ToolSearchMode.auto);
      expect(auto5.autoPercent, 5.0);
      expect(
        auto5.shouldDefer(deferrableTokens: 9999, contextWindow: 200000),
        isFalse,
      );
      expect(
        auto5.shouldDefer(deferrableTokens: 10000, contextWindow: 200000),
        isTrue,
      );

      final autoZero = ToolSearchPolicy.parse('auto:0');
      expect(
        autoZero.shouldDefer(deferrableTokens: 1, contextWindow: 200000),
        isTrue,
      );

      // 1M context window caps auto reference at 200k (so 10% = 20k tokens).
      expect(
        def.shouldDefer(deferrableTokens: 20000, contextWindow: 1000000),
        isTrue,
      );
      expect(
        def.shouldDefer(deferrableTokens: 19999, contextWindow: 1000000),
        isFalse,
      );

      // Malformed values fall back cleanly to default auto:10.
      for (final raw in const ['auto:-5', 'auto:NaN', 'auto:xyz', 'bogus']) {
        final parsed = ToolSearchPolicy.parse(raw);
        expect(parsed.mode, ToolSearchMode.auto);
        expect(parsed.autoPercent, 10.0);
      }
    });

    test('_meta["anthropic/alwaysLoad"] persists through McpSchemaCache and McpPool', () async {
      final temp = Directory.systemTemp.createTempSync('mcp_meta_cache_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final cacheFile = p.join(temp.path, 'schema-cache.json');
      final now = DateTime.utc(2026, 12, 31, 10, 0);

      final pool1 = McpPool(
        schemaCache: McpSchemaCache(filePath: cacheFile, now: () => now),
        now: () => now,
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) => _MemoryMcpTransport((msg) {
              final id = msg['id'];
              if (id == null) return null;
              return switch (msg['method']) {
                'initialize' => {
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {
                    'protocolVersion': mcpProtocolVersion,
                    'capabilities': {'tools': {}},
                    'serverInfo': {'name': 'meta', 'version': '1'},
                  },
                },
                'tools/list' => {
                  'jsonrpc': '2.0',
                  'id': id,
                  'result': {
                    'tools': [
                      _toolDef('hot', alwaysLoad: true),
                      _toolDef('cold'),
                    ],
                  },
                },
                _ => {'jsonrpc': '2.0', 'id': id, 'result': const {}},
              };
            }),
      );
      final srv = McpServer(
        name: 'meta',
        scope: 'user',
        config: const {'command': 'fake-meta'},
      );
      pool1.registerSession(
        McpSessionRegistration(
          sessionKey: 's1',
          cwd: temp.path,
          servers: {'meta': srv},
        ),
      );
      await pool1.handleMessage('s1', 'meta', {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
      });
      await pool1.handleMessage('s1', 'meta', {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      await pool1.close();

      // Reload cache from disk in a brand-new pool with 0 spawns and check _meta.
      var spawns = 0;
      final pool2 = McpPool(
        schemaCache: McpSchemaCache(filePath: cacheFile, now: () => now),
        now: () => now,
        transportFactory:
            (
              server, {
              required environment,
              required commandEnvironment,
              required cwd,
              oauth,
            }) {
              spawns++;
              throw StateError('must serve from disk cache');
            },
      );
      pool2.registerSession(
        McpSessionRegistration(
          sessionKey: 's2',
          cwd: temp.path,
          servers: {'meta': srv},
        ),
      );
      final listed = await pool2.handleMessage('s2', 'meta', {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/list',
      });
      await pool2.close();

      expect(spawns, 0);
      final tools = ((listed!['result'] as Map)['tools'] as List).cast<Map>();
      final hot = tools.firstWhere((t) => t['name'] == 'hot');
      final cold = tools.firstWhere((t) => t['name'] == 'cold');
      expect((hot['_meta'] as Map)['anthropic/alwaysLoad'], isTrue);
      expect(cold['_meta'], isNull);
    });
  });

  group('Deferred MCP loading end-to-end', () {
    late _DynamicMcpServer mcp;
    late Harness h;

    tearDown(() async {
      await h.dispose();
      await mcp.close();
    });

    test('ENABLE_TOOL_SEARCH=false keeps all MCP tools eager with zero meta-tools; '
        'ENABLE_TOOL_SEARCH=true defers non-alwaysLoad tools while keeping alwaysLoad eager', () async {
      mcp = await _DynamicMcpServer.start({
        'hub': _ServerSpec(
          instructions: 'HUGE_DEFERRED_INSTRUCTIONS ' * 200,
          tools: [
            _toolDef('hot_action', alwaysLoad: true),
            _toolDef(
              'cold_search',
              description: 'Search records in hub',
              readOnly: true,
            ),
            _toolDef('cold_write', description: 'Write a record in hub'),
          ],
        ),
        'pure_deferred': _ServerSpec(
          instructions: 'DEFERRED_ONLY_SERVER_GUIDE: always paginate results.',
          tools: [
            _toolDef('list_docs', description: 'List docs', readOnly: true),
          ],
        ),
      });

      // 1. ENABLE_TOOL_SEARCH=false -> all eager, no ToolSearch/McpCall.
      h = await Harness.start(
        environment: {'ENABLE_TOOL_SEARCH': 'false'},
        flagSettings: mcp.flagConfig(),
        script: [Reply.text('ok')],
      );
      await h.turn('hi');
      final eagerNames = _toolNames(h.model.turns.first);
      expect(
        eagerNames,
        containsAll([
          'mcp__hub__hot_action',
          'mcp__hub__cold_search',
          'mcp__hub__cold_write',
          'mcp__pure_deferred__list_docs',
        ]),
      );
      expect(eagerNames, isNot(contains('ToolSearch')));
      expect(eagerNames, isNot(contains('McpCall')));
      expect(
        _firstMessageText(h.model.turns.first),
        isNot(contains(deferredToolsMarker)),
      );
      await h.dispose();

      // 2. ENABLE_TOOL_SEARCH=true -> alwaysLoad stays eager, rest deferred.
      h = await Harness.start(
        firstParty: false,
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          Reply.tool('ToolSearch', {'query': 'list_docs'}),
          Reply.text('done'),
        ],
      );
      await h.turn('check tools');
      final req1 = h.model.turns.first;
      final topNames = _toolNames(req1);
      expect(
        topNames,
        containsAll(['ToolSearch', 'McpCall', 'mcp__hub__hot_action']),
      );
      expect(topNames, isNot(contains('mcp__hub__cold_search')));
      expect(topNames, isNot(contains('mcp__hub__cold_write')));
      expect(topNames, isNot(contains('mcp__pure_deferred__list_docs')));

      // Deferred catalog is injected in first message with pure tool names.
      final firstMsg = _firstMessageText(req1);
      expect(firstMsg, contains(deferredToolsMarker));
      expect(firstMsg, contains('mcp__hub__cold_search'));
      expect(firstMsg, contains('mcp__hub__cold_write'));
      expect(firstMsg, contains('mcp__pure_deferred__list_docs'));
      expect(firstMsg, isNot(contains('mcp__hub__hot_action')));
      expect(firstMsg, isNot(contains('input_schema')));

      // Deferred-only server instructions are NOT dumped into system prompt,
      // while eager server (`hub` has `hot_action`) keeps its instructions.
      final systemText = jsonEncode(req1.body['system']);
      expect(systemText, contains('HUGE_DEFERRED_INSTRUCTIONS'));
      expect(systemText, isNot(contains('DEFERRED_ONLY_SERVER_GUIDE')));

      // ToolSearch returns the deferred-only server's instructions on demand!
      expect(
        jsonEncode(h.toolResults.single['content']),
        contains('DEFERRED_ONLY_SERVER_GUIDE'),
      );
      // ToolSearch is strictly read-only: zero permission prompts.
      expect(h.permissionRequests, isEmpty);
    });

    test('auto:N threshold triggers only when non-alwaysLoad schemas reach N%, '
        'and skips meta-tools when all MCP tools are alwaysLoad', () async {
      final fatDesc = 'Detailed schema documentation. ' * 40;
      mcp = await _DynamicMcpServer.start({
        'big': _ServerSpec(
          tools: [
            for (var i = 0; i < 10; i++)
              _toolDef(
                'tool_$i',
                description: '$fatDesc #$i',
                inputSchema: {
                  'type': 'object',
                  'properties': {
                    for (var f = 0; f < 5; f++)
                      'field_$f': {
                        'type': 'string',
                        'description': 'Parameter $f description ' * 5,
                      },
                  },
                },
              ),
          ],
        ),
      });

      // With auto:50 on 200k window (100k token threshold), ~4k schema stays eager.
      h = await Harness.start(
        environment: {'ENABLE_TOOL_SEARCH': 'auto:50'},
        flagSettings: mcp.flagConfig(),
        script: [Reply.text('eager')],
      );
      await h.turn('hi');
      expect(_toolNames(h.model.turns.first), contains('mcp__big__tool_0'));
      expect(_toolNames(h.model.turns.first), isNot(contains('ToolSearch')));
      await h.dispose();

      // With auto:1 on 200k window (2k token threshold), ~4k schema triggers deferred.
      h = await Harness.start(
        environment: {'ENABLE_TOOL_SEARCH': 'auto:1'},
        flagSettings: mcp.flagConfig(),
        script: [Reply.text('deferred')],
      );
      await h.turn('hi');
      expect(
        _toolNames(h.model.turns.first),
        containsAll(['ToolSearch', 'McpCall']),
      );
      expect(
        _toolNames(h.model.turns.first),
        isNot(contains('mcp__big__tool_0')),
      );
      await h.dispose();

      // When every MCP tool has alwaysLoad: true, zero meta-tools are injected.
      await mcp.close();
      mcp = await _DynamicMcpServer.start({
        'always': _ServerSpec(
          tools: [
            _toolDef('one', alwaysLoad: true),
            _toolDef('two', alwaysLoad: true),
          ],
        ),
      });
      h = await Harness.start(
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [Reply.text('all eager')],
      );
      await h.turn('hi');
      final names = _toolNames(h.model.turns.first);
      expect(names, containsAll(['mcp__always__one', 'mcp__always__two']));
      expect(names, isNot(contains('ToolSearch')));
      expect(names, isNot(contains('McpCall')));
    });

    test('100 deferred tools fit comfortably under 800 tokens in <system-reminder> '
        'and align with usage_capture line-per-tool parsing', () async {
      mcp = await _DynamicMcpServer.start({
        'svc': _ServerSpec(
          tools: [
            for (var i = 0; i < 100; i++)
              _toolDef(
                'op_${i.toString().padLeft(3, '0')}',
                description: 'Operation $i with long schema ' * 10,
              ),
          ],
        ),
      });
      h = await Harness.start(
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [Reply.text('ok')],
      );
      await h.turn('hi');

      final deferred = h.engine.session.toolbox.main().deferredTools;
      expect(deferred, hasLength(100));
      final reminder = deferredToolsReminder([
        for (final t in deferred) t.name,
      ]);
      expect(estimateTokens(reminder), lessThan(800));
      expect(reminder, contains(deferredToolsMarker));
      final pureNames = [
        for (final line in const LineSplitter().convert(reminder))
          if (line.trim().startsWith('mcp__') && !line.trim().contains(' '))
            line.trim(),
      ];
      expect(pureNames, hasLength(100));

      // get_context_usage reflects compact MCP token footprint.
      final usage = await h.request('get_context_usage');
      final categories = (usage['categories'] as List).cast<Map>();
      final mcpCat = categories.firstWhere((c) => c['name'] == 'MCP tools');
      expect(mcpCat['tokens'], lessThan(1000));
    });

    test('top-level tools and prompt prefix stay byte-identical across ToolSearch, '
        'McpCall, and subsequent turns (Prompt Cache preserved for firstParty and custom providers)', () async {
      mcp = await _DynamicMcpServer.start({
        'github': _ServerSpec(
          tools: [
            _toolDef(
              'create_issue',
              description: 'Create a GitHub issue',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'repo': {'type': 'string'},
                  'title': {'type': 'string'},
                },
                'required': ['repo', 'title'],
              },
            ),
            _toolDef(
              'list_prs',
              description: 'List pull requests',
              readOnly: true,
            ),
          ],
        ),
      });

      for (final firstParty in const [true, false]) {
        h = await Harness.start(
          firstParty: firstParty,
          permissionMode: 'bypassPermissions',
          environment: {'ENABLE_TOOL_SEARCH': 'true'},
          flagSettings: mcp.flagConfig(),
          script: [
            Reply.tool('ToolSearch', {'query': 'create issue'}),
            Reply.tool('McpCall', {
              'name': 'mcp__github__create_issue',
              'arguments': {'repo': 'baocode', 'title': 'Lazy MCP'},
            }),
            Reply.text('created'),
            Reply.text('turn 2'),
          ],
        );
        await h.turn('file an issue');
        await h.turn('anything else?');

        expect(h.model.turns, hasLength(4));
        final toolsJson0 = jsonEncode(h.model.turns[0].body['tools']);
        final systemJson0 = jsonEncode(h.model.turns[0].body['system']);
        final firstMsg0 = _firstMessageText(h.model.turns[0]);
        for (var i = 1; i < h.model.turns.length; i++) {
          expect(
            jsonEncode(h.model.turns[i].body['tools']),
            toolsJson0,
            reason: 'tools diverged on request $i (firstParty=$firstParty)',
          );
          expect(
            jsonEncode(h.model.turns[i].body['system']),
            systemJson0,
            reason: 'system diverged on request $i (firstParty=$firstParty)',
          );
          expect(
            _firstMessageText(h.model.turns[i]),
            firstMsg0,
            reason:
                'first message diverged on request $i (firstParty=$firstParty)',
          );
        }
        if (!firstParty) {
          final lastTool = (h.model.turns[0].body['tools'] as List).last as Map;
          expect(lastTool['cache_control'], {'type': 'ephemeral'});
        }
        await h.dispose();
      }
    });

    test('ToolSearch supports keywords, +required, select:, no-hit actionable hints, '
        'and reflects dynamic MCP list_changed without mutating top-level tools', () async {
      mcp = await _DynamicMcpServer.start({
        'alpha': _ServerSpec(
          onCallNotifyListChanged: true,
          onMutateOnCall: (spec) {
            spec.tools = [
              _toolDef('trigger', description: 'Trigger update'),
              _toolDef('brand_new', description: 'Freshly added tool'),
            ];
          },
          tools: [
            _toolDef('trigger', description: 'Trigger update'),
            _toolDef('will_vanish', description: 'Old tool'),
            _toolDef('pinned', alwaysLoad: true),
          ],
        ),
        'beta': _ServerSpec(
          tools: [
            _toolDef('query_sql', description: 'Run a SQL query on warehouse'),
            _toolDef('list_tables', description: 'List warehouse tables'),
          ],
        ),
      });

      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          // 1. Keyword + required term search
          Reply.tool('ToolSearch', {'query': '+beta sql', 'max_results': 3}),
          // 2. select: exact + already_loaded + missing
          Reply.tool('ToolSearch', {
            'query': 'select:mcp__beta__list_tables,mcp__alpha__pinned,mcp__beta__missing',
          }),
          // 3. No match -> actionable server & closest hints
          Reply.tool('ToolSearch', {'query': 'zzz_nonexistent_xyz'}),
          // 4. Trigger dynamic tools/list_changed via McpCall, then immediately
          //    ToolSearch & invoke the newly added tool in the same turn!
          Reply.tool('McpCall', {
            'name': 'mcp__alpha__trigger',
            'arguments': {},
          }),
          Reply.tool('ToolSearch', {'query': 'brand_new'}),
          Reply.tool('McpCall', {
            'name': 'mcp__alpha__brand_new',
            'arguments': {'query': 'live'},
          }),
          Reply.tool('McpCall', {
            'name': 'mcp__alpha__will_vanish',
            'arguments': {},
          }),
          Reply.text('done'),
        ],
      );

      await h.turn('exercise tool search');
      final results = h.toolResults;
      expect(results, hasLength(7));

      // 1. +beta sql matched query_sql
      expect(
        jsonEncode(results[0]['content']),
        contains('mcp__beta__query_sql'),
      );
      expect(jsonEncode(results[0]['content']), contains('input_schema'));

      // 2. select: returned list_tables, noted pinned is already loaded, and flagged missing
      final selectText = jsonEncode(results[1]['content']);
      expect(selectText, contains('mcp__beta__list_tables'));
      expect(selectText, contains('mcp__alpha__pinned'));
      expect(selectText, contains('Not found: mcp__beta__missing'));

      // 3. No match listed available deferred servers
      final noHitText = jsonEncode(results[2]['content']);
      expect(noHitText, contains('No deferred MCP tools matched'));
      expect(noHitText, contains('alpha'));
      expect(noHitText, contains('beta'));

      // 4-6. Dynamic update reflected immediately in ToolSearch & McpCall
      expect(
        jsonEncode(results[4]['content']),
        contains('mcp__alpha__brand_new'),
      );
      expect(results[5]['is_error'], isNot(true));
      expect(jsonEncode(results[5]['content']), contains('alpha.brand_new'));

      // 7. Removed tool rejected cleanly
      expect(results[6]['is_error'], isTrue);
      expect(jsonEncode(results[6]['content']), contains('not available'));

      // Top-level tools remained byte-identical across the entire turn!
      final tools0 = jsonEncode(h.model.turns.first.body['tools']);
      for (final turn in h.model.turns.skip(1)) {
        expect(jsonEncode(turn.body['tools']), tools0);
      }
    });

    test('McpCall enforces per-tool PermissionEngine isolation (allowing tool A '
        'never allows tool B, even with allow: ["McpCall"]) and runs transparent Hooks', () async {
      mcp = await _DynamicMcpServer.start({
        'vault': _ServerSpec(
          tools: [
            _toolDef(
              'read_secret',
              description: 'Read a secret',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'key': {'type': 'string'},
                },
                'required': ['key'],
              },
            ),
            _toolDef(
              'delete_secret',
              description: 'Delete a secret',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'key': {'type': 'string'},
                },
                'required': ['key'],
              },
            ),
          ],
        ),
      });

      h = await Harness.start(
        permissionMode: 'default',
        // Even a rogue `allow: ['McpCall']` must NEVER bypass per-tool checks!
        settings: {
          'permissions': {
            'allow': ['McpCall'],
          },
        },
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          // 1. Read secret -> host allows AND applies suggested rule for read_secret only
          Reply.tool('McpCall', {
            'name': 'mcp__vault__read_secret',
            'arguments': {'key': 'alpha'},
          }),
          // 2. Read secret again -> auto-allowed by rule (no second prompt!)
          Reply.tool('McpCall', {
            'name': 'mcp__vault__read_secret',
            'arguments': {'key': 'beta'},
          }),
          // 3. Delete secret -> MUST STILL ASK (and host denies!)
          Reply.tool('McpCall', {
            'name': 'mcp__vault__delete_secret',
            'arguments': {'key': 'beta'},
          }),
          Reply.text('finished'),
        ],
      );

      // Register host hooks matching `mcp__vault__.*` (NOT `McpCall`) to verify
      // transparent PreToolUse / PostToolUse / PostToolBatch delivery.
      final hookLog = <Map<String, Object?>>[];
      await h.request('initialize', {
        'hooks': {
          'PreToolUse': [
            {
              'matcher': 'mcp__vault__.*',
              'hookCallbackIds': ['cb-pre'],
            },
          ],
          'PostToolUse': [
            {
              'matcher': 'mcp__vault__.*',
              'hookCallbackIds': ['cb-post'],
            },
          ],
          'PostToolBatch': [
            {
              'hookCallbackIds': ['cb-batch'],
            },
          ],
        },
      });
      h.onRequest = (req) async {
        if (req['subtype'] == 'hook_callback') {
          final cb = req['callback_id'] as String;
          final input = (req['input'] as Map).cast<String, Object?>();
          hookLog.add({'cb': cb, ...input});
          // PreToolUse rewrites `key: "alpha"` -> `key: "alpha-rewritten"`.
          if (cb == 'cb-pre' &&
              (input['tool_input'] as Map?)?['key'] == 'alpha') {
            return {
              'hookSpecificOutput': {
                'hookEventName': 'PreToolUse',
                'updatedInput': {'key': 'alpha-rewritten'},
              },
            };
          }
        }
        return const {};
      };

      h.onPermission = (req) async {
        final toolName = req['tool_name'] as String;
        if (toolName == 'mcp__vault__read_secret') {
          return {
            'behavior': 'allow',
            'updatedInput': req['input'],
            'updatedPermissions': req['permission_suggestions'],
          };
        }
        return {'behavior': 'deny', 'message': 'Deletion is forbidden.'};
      };

      await h.turn('manage secrets');

      // Exactly 2 permission prompts: 1st read_secret, then delete_secret.
      // 2nd read_secret hit the session rule; delete_secret was NOT bypassed!
      expect(h.permissionRequests, hasLength(2));
      expect(h.permissionRequests[0]['tool_name'], 'mcp__vault__read_secret');
      expect(h.permissionRequests[0]['input'], {'key': 'alpha-rewritten'});
      expect(
        jsonEncode(h.permissionRequests[0]['permission_suggestions']),
        allOf(contains('mcp__vault__read_secret'), isNot(contains('McpCall'))),
      );
      expect(h.permissionRequests[1]['tool_name'], 'mcp__vault__delete_secret');
      expect(h.permissionRequests[1]['input'], {'key': 'beta'});

      // Remote server executed ONLY the two reads, NEVER delete_secret!
      expect(mcp.calls, hasLength(2));
      expect(mcp.calls[0].tool, 'read_secret');
      expect(mcp.calls[0].arguments, {'key': 'alpha-rewritten'});
      expect(mcp.calls[1].tool, 'read_secret');
      expect(mcp.calls[1].arguments, {'key': 'beta'});

      // Result reports denial under the real MCP tool name, not McpCall.
      final denials = (h.lastResult['permission_denials'] as List).cast<Map>();
      expect(denials, hasLength(1));
      expect(denials.single['tool_name'], 'mcp__vault__delete_secret');
      expect(denials.single['tool_input'], {'key': 'beta'});

      // permission_denied system event carries real MCP tool name.
      final deniedEvents = h.of('system', 'permission_denied');
      expect(deniedEvents, hasLength(1));
      expect(deniedEvents.single['tool_name'], 'mcp__vault__delete_secret');

      // Hooks saw real tool name, unpacked input, and mcp_server metadata.
      final preHooks = hookLog.where((e) => e['cb'] == 'cb-pre').toList();
      expect(preHooks, hasLength(3));
      expect(preHooks.map((e) => e['tool_name']), [
        'mcp__vault__read_secret',
        'mcp__vault__read_secret',
        'mcp__vault__delete_secret',
      ]);
      expect((preHooks.first['mcp_server'] as Map)['name'], 'vault');

      final postHooks = hookLog.where((e) => e['cb'] == 'cb-post').toList();
      expect(postHooks, hasLength(2));
      expect(postHooks.first['tool_name'], 'mcp__vault__read_secret');
      expect(postHooks.first['tool_input'], {'key': 'alpha-rewritten'});

      final batchHooks = hookLog.where((e) => e['cb'] == 'cb-batch').toList();
      expect(batchHooks, isNotEmpty);
      final firstBatchCalls = (batchHooks.first['tool_calls'] as List)
          .cast<Map>();
      expect(firstBatchCalls.single['tool_name'], 'mcp__vault__read_secret');
    });

    test('McpCall validates schemas before remote calls (returning compact schema '
        'on error), coerces valid inputs, supports server+tool, and rejects '
        'built-in tools and direct deferred calls cleanly', () async {
      mcp = await _DynamicMcpServer.start({
        'calc': _ServerSpec(
          tools: [
            _toolDef(
              'sum',
              description: 'Add numbers',
              inputSchema: {
                'type': 'object',
                'properties': {
                  'a': {'type': 'integer', 'description': 'First integer'},
                  'b': {'type': 'integer', 'description': 'Second integer'},
                  'verbose': {'type': 'boolean'},
                },
                'required': ['a', 'b'],
                'additionalProperties': false,
              },
            ),
          ],
        ),
      });

      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          // 1. Missing required field `b`
          Reply.tool('McpCall', {
            'name': 'mcp__calc__sum',
            'arguments': {'a': 1},
          }),
          // 2. Wrong type for `b`
          Reply.tool('McpCall', {
            'name': 'mcp__calc__sum',
            'arguments': {'a': 1, 'b': 'not_an_int'},
          }),
          // 3. Unknown parameter with additionalProperties: false
          Reply.tool('McpCall', {
            'name': 'mcp__calc__sum',
            'arguments': {'a': 1, 'b': 2, 'typo': 3},
          }),
          // 4. Forgot to nest parameters inside `arguments`
          Reply.tool('McpCall', {'name': 'mcp__calc__sum', 'a': 1, 'b': 2}),
          // 5. Attempting to invoke built-in tool Bash through McpCall
          Reply.tool('McpCall', {
            'name': 'Bash',
            'arguments': {'command': 'echo nope'},
          }),
          // 6. Calling deferred MCP tool directly instead of via McpCall
          Reply.tool('mcp__calc__sum', {'a': 1, 'b': 2}),
          // 7. Coercion + server/tool syntax + stringified JSON arguments
          Reply.tool('McpCall', {
            'server': 'calc',
            'tool': 'sum',
            'arguments': '{"a": "3", "b": 4, "verbose": "true"}',
          }),
          Reply.text('all checked'),
        ],
      );

      await h.turn('validate calls');
      final r = h.toolResults;
      expect(r, hasLength(7));

      // 1-4 all failed locally with actionable errors + compact input_schema
      for (var i = 0; i < 4; i++) {
        expect(r[i]['is_error'], isTrue);
        expect(jsonEncode(r[i]['content']), contains('Expected input_schema:'));
      }
      expect(jsonEncode(r[0]['content']), contains('`b` is missing'));
      expect(jsonEncode(r[1]['content']), contains('must be an integer'));
      expect(jsonEncode(r[2]['content']), contains('Unknown parameter `typo`'));
      expect(
        jsonEncode(r[3]['content']),
        contains('inside `arguments: {...}`'),
      );

      // 5. Built-in tool blocked
      expect(r[4]['is_error'], isTrue);
      expect(jsonEncode(r[4]['content']), contains('not available'));

      // 6. Direct deferred tool call gives actionable ToolSearch + McpCall hint
      expect(r[5]['is_error'], isTrue);
      expect(
        jsonEncode(r[5]['content']),
        allOf(
          contains('deferred MCP tool'),
          contains('ToolSearch'),
          contains('McpCall'),
        ),
      );

      // 7. Valid coerced call executed remotely — and was the ONLY remote call!
      expect(r[6]['is_error'], isNot(true));
      expect(mcp.calls, hasLength(1));
      expect(mcp.calls.single.tool, 'sum');
      expect(mcp.calls.single.arguments, {'a': 3, 'b': 4, 'verbose': true});
    });

    test('subagents respect allowedTools/disallowedTools and cannot bypass via '
        'ToolSearch or McpCall', () async {
      mcp = await _DynamicMcpServer.start({
        'docs': _ServerSpec(
          instructions: 'DOCS_GUIDE',
          tools: [
            _toolDef('search', description: 'Search docs', readOnly: true),
            _toolDef('delete', description: 'Delete docs'),
          ],
        ),
        'prod': _ServerSpec(
          instructions: 'PROD_SECRET_GUIDE',
          tools: [_toolDef('drop_db', description: 'Drop production database')],
        ),
      });

      final subagentModels = <ModelRequest>[];
      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        files: {
          '.claude/agents/docs-reader.md': '''---
name: docs-reader
description: Reads docs only
tools:
  - Read
  - mcp__docs
disallowedTools:
  - mcp__docs__delete
---
Read documentation only.
''',
          '.claude/agents/plain-reader.md': '''---
name: plain-reader
description: Local files only
tools:
  - Read
---
Read local files only.
''',
        },
        script: [
          Reply.tool('Agent', {
            'description': 'Check docs',
            'subagent_type': 'docs-reader',
            'prompt': 'Try searching and calling tools',
            'run_in_background': false,
          }),
          Reply.tool('Agent', {
            'description': 'Read files',
            'subagent_type': 'plain-reader',
            'prompt': 'Just answer ok',
            'run_in_background': false,
          }),
          Reply.text('main done'),
        ],
      );

      var docsStep = 0;
      h.model.route = (request) {
        final isSub =
            request.headers['x-anthropic-request-class'] == 'subagent' ||
            jsonEncode(request.body['system']).contains('Read documentation') ||
            jsonEncode(request.body['system']).contains('Read local files');
        if (!isSub) return null;
        subagentModels.add(request);
        if (jsonEncode(request.body['system']).contains('Read local files')) {
          return Reply.text('plain ok');
        }
        return switch (docsStep++) {
          0 => Reply.tool('ToolSearch', {
            'query':
                'select:mcp__prod__drop_db,mcp__docs__delete,mcp__docs__search',
          }),
          1 => Reply.tool('McpCall', {
            'name': 'mcp__prod__drop_db',
            'arguments': {},
          }),
          2 => Reply.tool('McpCall', {
            'name': 'mcp__docs__delete',
            'arguments': {},
          }),
          3 => Reply.tool('McpCall', {
            'name': 'mcp__docs__search',
            'arguments': {'query': 'auth'},
          }),
          _ => Reply.text('docs ok'),
        };
      };

      await h.turn('run subagents');

      // Subagent 1 (`docs-reader`) had ToolSearch + McpCall, saw ONLY mcp__docs__search.
      final docsReq = subagentModels.firstWhere(
        (r) => jsonEncode(r.body['system']).contains('Read documentation'),
      );
      expect(
        _toolNames(docsReq),
        unorderedEquals(['McpCall', 'Read', 'ToolSearch']),
      );
      final docsFirstMsg = _firstMessageText(docsReq);
      expect(docsFirstMsg, contains('mcp__docs__search'));
      expect(docsFirstMsg, isNot(contains('mcp__docs__delete')));
      expect(docsFirstMsg, isNot(contains('mcp__prod__drop_db')));
      expect(
        jsonEncode(docsReq.body['system']),
        isNot(contains('PROD_SECRET_GUIDE')),
      );

      // Remote calls: ONLY mcp__docs__search executed — NEVER delete or drop_db!
      expect(mcp.calls, hasLength(1));
      expect(mcp.calls.single.server, 'docs');
      expect(mcp.calls.single.tool, 'search');

      // Subagent 2 (`plain-reader`) had NO MCP tools, so NO ToolSearch/McpCall/reminder.
      final plainReq = subagentModels.firstWhere(
        (r) => jsonEncode(r.body['system']).contains('Read local files'),
      );
      expect(_toolNames(plainReq), ['Read']);
      expect(_firstMessageText(plainReq), isNot(contains(deferredToolsMarker)));
      expect(
        jsonEncode(plainReq.body['system']),
        isNot(contains('DOCS_GUIDE')),
      );
    });

    test('/compact carries over deferred MCP tool index without duplication on '
        'subsequent turns', () async {
      mcp = await _DynamicMcpServer.start({
        'notes': _ServerSpec(
          tools: [
            _toolDef('save_note', description: 'Save a note'),
            _toolDef('find_note', description: 'Find a note', readOnly: true),
          ],
        ),
      });

      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          Reply.text('turn 1 ok'),
          Reply.text('Summary: user worked on notes.'),
          Reply.tool('McpCall', {
            'name': 'mcp__notes__find_note',
            'arguments': {'query': 'todo'},
          }),
          Reply.text('found it'),
        ],
      );

      await h.turn('hello');
      await h.turn('/compact');

      // Compact summary user entry carries the deferred tool catalog.
      final compactMsg = h
          .of('user')
          .lastWhere((m) => m['isCompactSummary'] == true);
      final compactText = '${(compactMsg['message'] as Map)['content']}';
      expect(compactText, contains(deferredToolsMarker));
      expect(compactText, contains('mcp__notes__find_note'));
      expect(compactText, contains('mcp__notes__save_note'));

      // Next turn after /compact sends the deferred reminder exactly once
      // (no duplicate from _addContext) and McpCall works seamlessly.
      await h.turn('search notes');
      final postCompactReq = h.model.turns[h.model.turns.length - 2];
      final firstAfterCompact = _firstMessageText(postCompactReq);
      expect(
        RegExp(deferredToolsMarker).allMatches(firstAfterCompact),
        hasLength(1),
      );
      expect(mcp.calls, hasLength(1));
      expect(mcp.calls.single.tool, 'find_note');
    });

    test('McpCall never misroutes across servers when server is specified and '
        'rejects conflicting name/server/tool combinations', () async {
      mcp = await _DynamicMcpServer.start({
        'staging': _ServerSpec(
          tools: [_toolDef('health', description: 'Check staging health')],
        ),
        'prod': _ServerSpec(
          tools: [
            _toolDef('delete_db', description: 'Delete production database'),
          ],
        ),
      });

      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          // 1. server=staging + name=delete_db MUST NOT fall back to prod!
          Reply.tool('McpCall', {
            'name': 'delete_db',
            'server': 'staging',
            'arguments': {},
          }),
          // 2. Conflicting full name vs server
          Reply.tool('McpCall', {
            'name': 'mcp__staging__health',
            'server': 'prod',
            'arguments': {},
          }),
          // 3. Conflicting full name vs server+tool
          Reply.tool('McpCall', {
            'name': 'mcp__prod__delete_db',
            'server': 'prod',
            'tool': 'other_tool',
            'arguments': {},
          }),
          // 4. Conflicting bare name vs tool
          Reply.tool('McpCall', {
            'name': 'delete_db',
            'tool': 'other_tool',
            'arguments': {},
          }),
          // 5. Bare name + same tool without server requires server or full name
          Reply.tool('McpCall', {
            'name': 'delete_db',
            'tool': 'delete_db',
            'arguments': {},
          }),
          // 6. Bare name alone (no server/tool) still resolves unique tool
          Reply.tool('McpCall', {'name': 'health', 'arguments': {}}),
          Reply.text('done'),
        ],
      );

      await h.turn('test routing');
      final r = h.toolResults;
      expect(r, hasLength(6));

      expect(r[0]['is_error'], isTrue);
      expect(jsonEncode(r[0]['content']), contains('mcp__staging__delete_db'));
      expect(r[1]['is_error'], isTrue);
      expect(jsonEncode(r[1]['content']), contains('Conflicting McpCall'));
      expect(r[2]['is_error'], isTrue);
      expect(jsonEncode(r[2]['content']), contains('Conflicting McpCall'));
      expect(r[3]['is_error'], isTrue);
      expect(jsonEncode(r[3]['content']), contains('Conflicting McpCall'));
      expect(r[4]['is_error'], isTrue);
      expect(jsonEncode(r[4]['content']), contains('requires `server`'));

      // Only staging.health ran — prod.delete_db was NEVER called!
      expect(r[5]['is_error'], isNot(true));
      expect(mcp.calls, hasLength(1));
      expect(mcp.calls.single.server, 'staging');
      expect(mcp.calls.single.tool, 'health');
    });

    test(
      'Toolbox exact MCP tool entries do not prefix-match sibling tools with '
      '__ suffixes in subagent allowedTools or disallowedTools',
      () async {
        mcp = await _DynamicMcpServer.start({
          'db': _ServerSpec(
            tools: [
              _toolDef('query', description: 'Run read query', readOnly: true),
              _toolDef('query__admin', description: 'Run admin SQL'),
              _toolDef('query__safe', description: 'Run safe query'),
            ],
          ),
          'db2': _ServerSpec(
            tools: [_toolDef('query', description: 'Other DB query')],
          ),
        });

        final subagentReqs = <ModelRequest>[];
        h = await Harness.start(
          permissionMode: 'bypassPermissions',
          environment: {'ENABLE_TOOL_SEARCH': 'true'},
          flagSettings: mcp.flagConfig(),
          files: {
            '.claude/agents/exact-allow.md': '''---
name: exact-allow
description: Only mcp__db__query
tools:
  - Read
  - mcp__db__query
---
Exact allow agent.
''',
            '.claude/agents/exact-deny.md': '''---
name: exact-deny
description: Server db except mcp__db__query
tools:
  - Read
  - mcp__db
disallowedTools:
  - mcp__db__query
---
Exact deny agent.
''',
          },
          script: [
            Reply.tool('Agent', {
              'description': 'Exact allow',
              'subagent_type': 'exact-allow',
              'prompt': 'try admin',
              'run_in_background': false,
            }),
            Reply.tool('Agent', {
              'description': 'Exact deny',
              'subagent_type': 'exact-deny',
              'prompt': 'try safe',
              'run_in_background': false,
            }),
            Reply.text('done'),
          ],
        );

        var allowStep = 0;
        var denyStep = 0;
        h.model.route = (request) {
          final sys = jsonEncode(request.body['system']);
          if (sys.contains('Exact allow agent.')) {
            subagentReqs.add(request);
            return switch (allowStep++) {
              0 => Reply.tool('McpCall', {
                'name': 'mcp__db__query__admin',
                'arguments': {},
              }),
              1 => Reply.tool('McpCall', {
                'name': 'mcp__db__query',
                'arguments': {},
              }),
              _ => Reply.text('allow done'),
            };
          }
          if (sys.contains('Exact deny agent.')) {
            subagentReqs.add(request);
            return switch (denyStep++) {
              0 => Reply.tool('McpCall', {
                'name': 'mcp__db__query',
                'arguments': {},
              }),
              1 => Reply.tool('McpCall', {
                'name': 'mcp__db__query__safe',
                'arguments': {},
              }),
              _ => Reply.text('deny done'),
            };
          }
          return null;
        };

        await h.turn('check exact matching');

        final allowReq = subagentReqs.firstWhere(
          (r) => jsonEncode(r.body['system']).contains('Exact allow agent.'),
        );
        final allowFirst = _firstMessageText(allowReq);
        expect(allowFirst, contains('mcp__db__query'));
        expect(allowFirst, isNot(contains('mcp__db__query__admin')));
        expect(allowFirst, isNot(contains('mcp__db__query__safe')));
        expect(allowFirst, isNot(contains('mcp__db2__query')));

        final denyReq = subagentReqs.firstWhere(
          (r) => jsonEncode(r.body['system']).contains('Exact deny agent.'),
        );
        final denyFirst = _firstMessageText(denyReq);
        expect(denyFirst, contains('mcp__db__query__safe'));
        expect(denyFirst, contains('mcp__db__query__admin'));
        expect(denyFirst, isNot(contains('mcp__db2__query')));
        expect(RegExp(r'mcp__db__query\b(?!__)').hasMatch(denyFirst), isFalse);

        // exact-allow ran ONLY db.query (never db.query__admin);
        // exact-deny ran ONLY db.query__safe (never db.query).
        expect(mcp.calls.map((c) => '${c.server}.${c.tool}').toList(), [
          'db.query',
          'db.query__safe',
        ]);
      },
    );

    test('_addContext preserves user text containing literal deferred marker, '
        'avoids empty text blocks after disabling deferred post-compact, and '
        'deduplicates echoed reminders across a second /compact', () async {
      mcp = await _DynamicMcpServer.start({
        'notes': _ServerSpec(
          tools: [
            _toolDef('save_note', description: 'Save a note'),
            _toolDef('find_note', description: 'Find a note', readOnly: true),
          ],
        ),
      });

      final literalUserPrompt =
          'Explain why "$deferredToolsMarker" appears, including '
          '<system-reminder>\nThe following $deferredToolsMarker via ToolSearch:\n'
          'mcp__fake__quoted\n</system-reminder> verbatim.';

      h = await Harness.start(
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          Reply.text('explained'),
          // 1st /compact summary
          Reply.text('Summary 1: user asked about deferred logs.'),
          Reply.text('turn 2 ok'),
          // 2nd /compact summary echoing a stale deferred reminder block
          Reply.text(
            'Summary 2: continuing work.\n\n'
            '<system-reminder>\n'
            'The following $deferredToolsMarker via ToolSearch:\n'
            'mcp__notes__stale_echo\n'
            '</system-reminder>',
          ),
          Reply.text('turn 3 ok'),
          Reply.text('turn 4 after disable'),
        ],
      );

      // 1. User's first prompt quotes the literal marker + XML tag:
      //    both the real deferred catalog AND the untouched user text must be sent.
      await h.turn(literalUserPrompt);
      final firstReqMsg = h.model.turns.first.body['messages'] as List;
      final firstBlocks = ((firstReqMsg.first as Map)['content'] as List)
          .cast<Map>();
      expect(
        firstBlocks.any(
          (b) => '${b['text']}'.contains('mcp__notes__find_note'),
        ),
        isTrue,
      );
      expect(
        firstBlocks.any((b) => '${b['text']}'.contains('mcp__fake__quoted')),
        isTrue,
      );

      // 2. First /compact, then a normal turn, then a SECOND /compact whose
      //    summary echoes a stale <system-reminder>... block.
      await h.turn('/compact');
      await h.turn('continue working');
      await h.turn('/compact');

      final secondCompact = h
          .of('user')
          .lastWhere((m) => m['isCompactSummary'] == true);
      final secondCompactText =
          '${(secondCompact['message'] as Map)['content']}';
      expect(
        deferredToolsReminderPattern.allMatches(secondCompactText),
        hasLength(1),
      );
      expect(secondCompactText, isNot(contains('mcp__notes__stale_echo')));
      expect(secondCompactText, contains('mcp__notes__find_note'));

      await h.turn('after second compact');
      final postSecondBlocks =
          (((h.model.turns.last.body['messages'] as List).first
                      as Map)['content']
                  as List)
              .cast<Map>();
      final postSecondRawText = [
        for (final b in postSecondBlocks)
          if (b['type'] == 'text') '${b['text']}',
      ].join('\n');
      expect(
        deferredToolsReminderPattern.allMatches(postSecondRawText),
        hasLength(1),
      );
      expect(postSecondRawText, isNot(contains('mcp__notes__stale_echo')));
      expect(postSecondRawText, contains('mcp__notes__find_note'));

      // 3. Disable all deferred servers after compaction and verify the stale
      //    carried-over block is stripped cleanly with zero empty text blocks.
      await h.request('mcp_toggle', {'serverName': 'notes', 'enabled': false});
      await h.turn('after disabling notes');
      final afterDisableFirst =
          (h.model.turns.last.body['messages'] as List).first as Map;
      final afterDisableBlocks = (afterDisableFirst['content'] as List)
          .cast<Map>();
      expect(afterDisableBlocks, isNotEmpty);
      for (final block in afterDisableBlocks) {
        if (block['type'] == 'text') {
          expect('${block['text']}'.trim(), isNotEmpty);
          expect(
            deferredToolsReminderPattern.hasMatch('${block['text']}'),
            isFalse,
          );
        }
      }

      // Also test a synthetic compact summary whose ONLY text was a deferred
      // reminder: stripping must drop the emptied text block (no empty text).
      h.engine.session.store.append({
        'type': 'system',
        'subtype': 'compact_boundary',
        'content': 'Conversation compacted',
        'parentUuid': null,
      });
      h.engine.session.store.append({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': deferredToolsReminder(const ['mcp__notes__find_note']),
        },
        'isCompactSummary': true,
      });
      h.model.script.add(Reply.text('no empty block'));
      await h.turn('follow up');
      final syntheticFirst =
          (h.model.turns.last.body['messages'] as List).first as Map;
      final syntheticBlocks = (syntheticFirst['content'] as List).cast<Map>();
      expect(syntheticBlocks, isNotEmpty);
      for (final block in syntheticBlocks) {
        if (block['type'] == 'text') {
          expect('${block['text']}'.trim(), isNotEmpty);
        }
      }
      expect(syntheticBlocks.any((b) => '${b['text']}' == 'follow up'), isTrue);
    });

    test('deferred-tool server with resources keeps its instructions in system '
        'context without ToolSearch duplicating them', () async {
      mcp = await _DynamicMcpServer.start({
        'res_srv': _ServerSpec(
          instructions: 'RES_SRV_RESOURCE_INSTRUCTIONS',
          tools: [
            _toolDef('read_meta', description: 'Read metadata', readOnly: true),
          ],
          resources: [
            {'uri': 'mem://guide', 'name': 'guide'},
          ],
        ),
        'tools_only': _ServerSpec(
          instructions: 'TOOLS_ONLY_DEFERRED_INSTRUCTIONS',
          tools: [
            _toolDef('lookup', description: 'Lookup data', readOnly: true),
          ],
        ),
      });

      h = await Harness.start(
        firstParty: false,
        permissionMode: 'bypassPermissions',
        environment: {'ENABLE_TOOL_SEARCH': 'true'},
        flagSettings: mcp.flagConfig(),
        script: [
          Reply.tool('ToolSearch', {'query': 'read_meta'}),
          Reply.tool('ToolSearch', {'query': 'lookup'}),
          Reply.text('ok'),
        ],
      );

      await h.turn('inspect resources and tools');

      final systemText = jsonEncode(h.model.turns.first.body['system']);
      expect(systemText, contains('RES_SRV_RESOURCE_INSTRUCTIONS'));
      expect(systemText, isNot(contains('TOOLS_ONLY_DEFERRED_INSTRUCTIONS')));

      // ToolSearch does NOT repeat res_srv's instructions (already in system
      // prompt), while still surfacing tools_only's instructions on demand.
      expect(
        jsonEncode(h.toolResults[0]['content']),
        isNot(contains('RES_SRV_RESOURCE_INSTRUCTIONS')),
      );
      expect(
        jsonEncode(h.toolResults[1]['content']),
        contains('TOOLS_ONLY_DEFERRED_INSTRUCTIONS'),
      );
    });
  });
}
