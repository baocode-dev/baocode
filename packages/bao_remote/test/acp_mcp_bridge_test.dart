import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_remote/acp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<Map<String, Object?>> _postJsonRpc(
  Map server,
  Map<String, Object?> payload,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(Uri.parse(server['url'] as String));
    for (final header in server['headers'] as List) {
      request.headers.set(
        (header as Map)['name'] as String,
        header['value'] as String,
      );
    }
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (body.isEmpty) return {'_status': response.statusCode};
    return (jsonDecode(body) as Map).cast<String, Object?>();
  } finally {
    client.close();
  }
}

void main() {
  late Directory home;
  late String cwd;
  late HttpServer http;
  var initCalls = 0;

  setUp(() async {
    initCalls = 0;
    home = Directory.systemTemp.createTempSync('acp-mcp-bridge-');
    cwd = p.join(home.path, 'project');
    Directory(cwd).createSync(recursive: true);
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((request) async {
      final response = request.response;
      if (request.method != 'POST') {
        response.statusCode = 200;
        await response.close();
        return;
      }
      final msg = (jsonDecode(await utf8.decoder.bind(request).join()) as Map)
          .cast<String, Object?>();
      final id = msg['id'];
      if (id == null) {
        response.statusCode = 202;
        await response.close();
        return;
      }
      response.headers.contentType = ContentType.json;
      if (msg['method'] == 'initialize') initCalls++;
      response.write(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'result': switch (msg['method']) {
            'initialize' => {
              'protocolVersion': '2025-06-18',
              'capabilities': {'tools': {}, 'resources': {}, 'prompts': {}},
              'serverInfo': {'name': 'blender-mcp', 'version': '2.0.0'},
              'instructions': 'Use create_cube.',
            },
            'tools/list' => {
              'tools': [
                {
                  'name': 'create_cube',
                  'inputSchema': {'type': 'object'},
                },
              ],
            },
            'tools/call' => {
              'content': [
                {'type': 'text', 'text': 'cube created'},
              ],
            },
            'resources/list' => {
              'resources': [
                {'uri': 'blender://scene', 'name': 'Scene'},
              ],
            },
            'resources/read' => {
              'contents': [
                {'uri': 'blender://scene', 'text': 'Cube'},
              ],
            },
            'prompts/list' => {
              'prompts': [
                {'name': 'helper', 'arguments': []},
              ],
            },
            'prompts/get' => {
              'messages': [
                {
                  'role': 'user',
                  'content': {'type': 'text', 'text': 'prompt text'},
                },
              ],
            },
            _ => const <String, Object?>{},
          },
        }),
      );
      await response.close();
    });
  });

  tearDown(() async {
    await http.close(force: true);
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  test('AgyMcpBridge serves SDK and external MCP servers on one shared HTTP server', () async {
    File(p.join(cwd, '.mcp.json')).writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'blender': {
            'type': 'http',
            'url': 'http://127.0.0.1:${http.port}/mcp',
          },
        },
      }),
    );

    final recordedResults = <String>[];
    final bridge = AgyMcpBridge(
      cwd: cwd,
      directories: const [],
      baseEnvironment: {
        'HOME': home.path,
        'USERPROFILE': home.path,
        'CLAUDE_CONFIG_DIR': p.join(home.path, '.claude'),
      },
      flagSettings: const {},
      strictMcpConfig: false,
      sdkServers: const ['baocode'],
      hostRequest: (_, _) async => const {},
      onSdkMessage: (server, msg) async => {
        'jsonrpc': '2.0',
        'id': msg['id'],
        'result': {'ok': true},
      },
      onExternalToolResult: (server, msg, answer) =>
          recordedResults.add('$server:${(msg['params'] as Map)['name']}'),
    );
    addTearDown(bridge.close);

    final servers = await bridge.mcpServers();
    expect(servers.map((s) => s['name']), ['baocode', 'blender']);
    final baocode = servers.firstWhere((s) => s['name'] == 'baocode');
    final blender = servers.firstWhere((s) => s['name'] == 'blender');
    expect(
      Uri.parse('${blender['url']}').port,
      Uri.parse('${baocode['url']}').port,
    );

    final beforeInit = initCalls;
    final init = await _postJsonRpc(blender, {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    expect(initCalls, beforeInit);
    expect(
      (init['result'] as Map)['serverInfo'],
      containsPair('name', 'blender-mcp'),
    );

    final call = await _postJsonRpc(blender, {
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {'name': 'create_cube', 'arguments': const {}},
    });
    expect(jsonEncode(call['result']), contains('cube created'));
    expect(recordedResults, ['blender:create_cube']);

    final status = await bridge.mcpStatus();
    expect(
      (status['mcpServers'] as List).cast<Map>(),
      containsAll([
        allOf(containsPair('name', 'baocode'), containsPair('scope', 'sdk')),
        allOf(
          containsPair('name', 'blender'),
          containsPair('status', 'connected'),
        ),
      ]),
    );
  });
}
