import 'dart:convert';
import 'dart:io';

import 'package:baocode/customize/mcp_probe.dart';
import 'package:baocode/kernel/claude_code/claude_environment.dart';
import 'package:flutter_test/flutter_test.dart';

/// Checking a remote MCP server as `claude mcp list` does: its
/// `initialize` answered.
void main() {
  setUp(() {
    ClaudeEnvironment.use(const {});
    // Real connections: flutter_test's answer every request with 400.
    HttpOverrides.global = null;
  });
  tearDown(() => ClaudeEnvironment.use(null));

  test("Streamable HTTP: initialize sent as plain application/json, which "
      "strict servers insist on", () async {
    // As servers that compare the header whole do: 415 for a charset.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String?>[];
    final sessions = <String?>[];
    final versions = <String?>[];
    server.listen((request) async {
      final type = request.headers.value(HttpHeaders.contentTypeHeader);
      seen.add(type);
      final body = jsonDecode(await utf8.decodeStream(request)) as Map;
      if (body['method'] != 'initialize') {
        sessions.add(request.headers.value('mcp-session-id'));
        versions.add(request.headers.value('mcp-protocol-version'));
      }
      if (request.contentLength < 0) {
        request.response.statusCode = HttpStatus.lengthRequired;
      } else if (type != 'application/json') {
        request.response
          ..statusCode = HttpStatus.unsupportedMediaType
          ..write("Content-Type must be 'application/json'");
      } else if (body['method'] == 'notifications/initialized') {
        request.response.statusCode = HttpStatus.accepted;
      } else if (body['method'] == 'tools/list') {
        request.response
          ..headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream')
          ..write(
            'event: message\ndata: ${jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': {
                'tools': [
                  {'name': 'search', 'description': ' Finds things '},
                ],
              },
            })}\n\n',
          );
      } else {
        request.response
          ..headers.set(HttpHeaders.contentTypeHeader, 'application/json')
          ..headers.set('mcp-session-id', 's1')
          ..write(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': body['id'],
              'result': {
                'protocolVersion': '2025-06-18',
                'capabilities': <String, Object?>{},
                'serverInfo': {'name': 'strict', 'version': '1'},
              },
            }),
          );
      }
      await request.response.close();
    });

    final result = await platformMcpProber!({
      'type': 'http',
      'url': 'http://127.0.0.1:${server.port}/mcp',
    });
    expect(seen.toSet(), {'application/json'});
    expect(result.status, McpProbeStatus.connected, reason: result.message);
    // Its tools then, in the session it opened: for their switches.
    expect(sessions, ['s1', 's1']);
    expect(versions, ['2025-06-18', '2025-06-18']);
    expect(result.tools, [(name: 'search', description: 'Finds things')]);
  });

  for (final sse in [false, true]) {
    test('split, long tools/list response (SSE: $sse)', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final description = '工具' * 12000;
      server.listen((request) async {
        final message = jsonDecode(await utf8.decodeStream(request)) as Map;
        final response = request.response;
        switch (message['method']) {
          case 'initialize':
            response.headers.contentType = ContentType.json;
            response.write(
              '{"jsonrpc":"2.0","id":1,"result":{"capabilities":{"tools":{}}}}',
            );
          case 'notifications/initialized':
            response.statusCode = 202;
          case 'tools/list':
            response.bufferOutput = false;
            response.headers.contentType = sse
                ? ContentType('text', 'event-stream', charset: 'utf-8')
                : ContentType.json;
            if (sse) {
              response.write(': ping\n\ndata: {"method":"progress"}\n\ndata: ');
            }
            response.write('{"jsonrpc":"2.0","id":2,"result":{"tools":[');
            await response.flush();
            if (sse) response.write('\ndata: ');
            response.write('{"name":"first","description":"$description"},');
            await response.flush();
            response.write('{"name":"last"}]}}');
            if (sse) {
              // The answer ends with the event, not the connection.
              response.write('\n\n');
              await response.flush();
              return;
            }
        }
        await response.close();
      });
      final result = await platformMcpProber!({
        'type': 'http',
        'url': 'http://127.0.0.1:${server.port}/mcp',
      });
      expect(result.tools?.map((t) => t.name), ['first', 'last']);
      expect(result.tools!.first.description, description);
    });
  }

  test('a tools/list error is distinct from a valid empty list', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final message = jsonDecode(await utf8.decodeStream(request)) as Map;
      final response = request.response;
      if (message['id'] == null) {
        response.statusCode = HttpStatus.accepted;
      } else if (message['method'] == 'tools/list' &&
          request.uri.path == '/auth') {
        response.statusCode = HttpStatus.unauthorized;
      } else {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': message['id'],
            if (message['method'] == 'initialize')
              'result': {
                'capabilities': {'tools': {}},
              }
            else if (request.uri.path == '/empty')
              'result': {'tools': []}
            else if (request.uri.path == '/invalid')
              'result': {'tools': null}
            else
              'error': {'code': -32603, 'message': 'private server details'},
          }),
        );
      }
      await response.close();
    });
    Future<McpProbeResult> probe(String path) => platformMcpProber!({
      'type': 'http',
      'url': 'http://127.0.0.1:${server.port}/$path',
    });
    final failed = await probe('fail');
    expect(failed.status, McpProbeStatus.failed);
    expect(failed.message, contains('tools/list'));
    expect(failed.message, contains('-32603'));
    expect(failed.message, isNot(contains('private server details')));
    expect((await probe('auth')).status, McpProbeStatus.needsAuth);
    final invalid = await probe('invalid');
    expect(invalid.status, McpProbeStatus.failed);
    expect(invalid.message, 'tools/list: invalid response');
    final empty = await probe('empty');
    expect(empty.status, McpProbeStatus.connected);
    expect(empty.tools, isEmpty);
  });

  test('a command: its tools listed once it answers initialize', () async {
    // Answers each request by its id; tools/list with two tools.
    const script = r'''
while IFS= read -r line; do
  case "$line" in
    *'"id":1'*) printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"t","version":"2"}}}' ;;
    *tools/list*) printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"one","description":"First"},{"name":"two"}]}}' ;;
  esac
done
''';
    final result = await platformMcpProber!({
      'command': 'sh',
      'args': ['-c', script],
    });
    expect(result.status, McpProbeStatus.connected, reason: result.message);
    expect(result.server, 't 2');
    expect(result.tools, [
      (name: 'one', description: 'First'),
      (name: 'two', description: ''),
    ]);
  }, testOn: '!windows');

  test('a command that fails: its exit code and what it said, as said, '
      'lines whole however they come', () async {
    final result = await platformMcpProber!({
      'command': 'sh',
      'args': [
        '-c',
        // 文 split between two writes.
        r"printf '\344\270\255\346\226' >&2; sleep 0.2; "
            r"printf '\207: not found\nnext\n' >&2; exit 1",
      ],
    });
    expect(result.status, McpProbeStatus.failed);
    expect(result.exitCode, 1);
    expect(result.log, '中文: not found\nnext');
  }, testOn: '!windows');
}
