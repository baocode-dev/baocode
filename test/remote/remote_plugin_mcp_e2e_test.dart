// Real Docker SSH end-to-end tests for local plugins operating on a remote SSH
// workspace via the desktop internal `remote` MCP server.
//
// Run via `./tool/remote_plugin_e2e.sh`, which starts a single Debian sshd
// container, cross-compiles `baocode-server` into a temp directory, sets
// `BAOCODE_REMOTE_PLUGIN_E2E` and `BAOCODE_REMOTE_SERVER_DIR`, executes this
// file, and cleans up on exit.
@Tags(['remote-plugin-e2e'])
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart' show ReadTool;
import 'package:bao_remote/client.dart';
import 'package:bao_remote/local.dart' show ClaudeEnvironment;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/mock/mock_kernels.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager_io.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets.dart';
import 'package:baocode/models/model_providers.dart' show ModelProviders;
import 'package:baocode/models/secret_store.dart';
import 'package:baocode/platform/data_dir.dart';
import 'package:baocode/remote/port_forwards.dart';
import 'package:baocode/remote/remote_claude.dart';
import 'package:baocode/remote/remote_command_proxy.dart';
import 'package:baocode/tool_plugins/tool_plugins.dart';
import 'package:baocode/tool_plugins/tool_spec.dart';
import 'package:baocode/remote/remote_mcp_server.dart';
import 'package:baocode/remote/remote_plugin_host.dart';
import 'package:baocode/remote/remote_skills.dart';
import 'package:baocode/remote/ssh_host.dart';
import 'package:baocode/remote/ssh_passwords.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'remote_harness.dart' show until;

const _hostAlias = 'e2e-remote';
const _bastionAlias = 'e2e-bastion';
const _remoteUser = 'test';
const _remoteHome = '/home/$_remoteUser';
const _remoteProj = '$_remoteHome/proj';
const _remoteProjUri = 'ssh://$_hostAlias$_remoteProj';
const _pluginAId = 'e2e-plugin-a';
const _pluginBId = 'e2e-plugin-b';
const _e2eTimeout = Timeout(Duration(minutes: 3));

/// Minimal Python 3 stdio NDJSON MCP server seeded inside the Docker container
/// to verify remote user MCP discovery + loopback TCP forwarding over SSH.
const _fakeStdioMcpPy = r'''
import json, sys

for raw in sys.stdin:
    line = raw.strip()
    if not line:
        continue
    msg = json.loads(line)
    req_id = msg.get("id")
    method = msg.get("method", "")
    if req_id is None:
        continue
    if method == "initialize":
        result = {
            "protocolVersion": msg.get("params", {}).get("protocolVersion", "2024-11-05"),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "docker-echo", "version": "1.0.0"},
        }
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {
            "tools": [
                {
                    "name": "remote_echo",
                    "description": "Echo a message from inside the Docker container",
                    "inputSchema": {
                        "type": "object",
                        "properties": {"msg": {"type": "string"}},
                        "required": ["msg"],
                    },
                }
            ]
        }
    elif method == "tools/call":
        params = msg.get("params", {})
        args = params.get("arguments", {}) or {}
        if params.get("name") == "remote_echo":
            result = {
                "content": [{"type": "text", "text": f"ECHO:{args.get('msg', '')}:FROM_DOCKER"}],
                "isError": False,
            }
        else:
            result = {
                "content": [{"type": "text", "text": f"Unknown tool: {params.get('name')}"}],
                "isError": True,
            }
    else:
        sys.stdout.write(json.dumps({
            "jsonrpc": "2.0",
            "id": req_id,
            "error": {"code": -32601, "message": f"Method not found: {method}"},
        }) + "\n")
        sys.stdout.flush()
        continue
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "result": result}) + "\n")
    sys.stdout.flush()
''';

/// Minimal valid single-page PDF containing the text "HELLO_DOCKER_PDF".
Uint8List _minimalPdfBytes() {
  const objects = [
    '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
    '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
    '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 100] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n',
    '4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n',
    '5 0 obj\n<< /Length 44 >>\nstream\nBT /F1 18 Tf 20 50 Td (HELLO_DOCKER_PDF) Tj ET\nendstream\nendobj\n',
  ];
  final buf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (final obj in objects) {
    offsets.add(buf.length);
    buf.write(obj);
  }
  final xrefOffset = buf.length;
  buf.writeln('xref');
  buf.writeln('0 ${objects.length + 1}');
  buf.writeln('0000000000 65535 f ');
  for (var i = 1; i < offsets.length; i++) {
    buf.writeln('${offsets[i].toString().padLeft(10, '0')} 00000 n ');
  }
  buf.writeln('trailer');
  buf.writeln('<< /Size ${objects.length + 1} /Root 1 0 R >>');
  buf.writeln('startxref');
  buf.writeln('$xrefOffset');
  buf.writeln('%%EOF');
  return Uint8List.fromList(latin1.encode(buf.toString()));
}

class _RecordingPortForwards extends PortForwards {
  _RecordingPortForwards({super.hosts});

  final List<({String host, String text})> notices = [];

  @override
  void notice(String host, String text) {
    notices.add((host: host, text: text));
  }
}

class _InjectControlTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final Completer<void> _exited = Completer<void>();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void inject(Map<String, Object?> msg) {
    if (!_out.isClosed) _out.add(msg);
  }

  @override
  void write(Map<String, Object?> message) {
    if (message['type'] == 'control_request') {
      final req = (message['request'] as Map?) ?? const {};
      inject({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': message['request_id'],
          'response': req['subtype'] == 'initialize'
              ? const <String, Object?>{
                  'commands': <Object?>[],
                  'models': <Object?>[],
                  'current_permission_mode': 'default',
                }
              : const <String, Object?>{},
        },
      });
    }
  }

  @override
  void close() {
    if (!_out.isClosed) unawaited(_out.close());
    if (!_exited.isCompleted) _exited.complete();
  }

  @override
  Future<void> get exited => _exited.future;
}

class _FakeRuntimeAssets implements PluginRuntimeAssets {
  _FakeRuntimeAssets(this._paths);

  final KernelHostRuntimePaths _paths;

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => _paths;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<List<CatalogEntry>?> refreshCatalog() async => null;

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) async {}
}

class _FakePluginChannel implements PluginTransportChannel {
  _FakePluginChannel(this.pluginId);

  final String pluginId;
  final StreamController<String> _stdout = StreamController<String>.broadcast();
  final StreamController<String> _stderr = StreamController<String>.broadcast();
  final Completer<int> _exit = Completer<int>();

  final List<Map<String, Object?>> received = [];
  final List<Map<String, Object?>> creates = [];
  final List<Map<String, Object?>> sends = [];
  final List<Map<String, Object?>> answers = [];
  int cancelCount = 0;

  @override
  Stream<String> get stdoutLines => _stdout.stream;

  @override
  Stream<String> get stderrLines => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  void sendResult(Object id, Object? result) {
    if (!_stdout.isClosed) {
      _stdout.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  void sendNotification(String method, Object? params) {
    if (!_stdout.isClosed) {
      _stdout.add(
        jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
      );
    }
  }

  void emitEvent(String instanceId, Map<String, Object?> event) {
    sendNotification('session/event', {
      'instanceId': instanceId,
      'event': event,
    });
  }

  @override
  void writeLine(String line) {
    final msg = (jsonDecode(line) as Map).cast<String, Object?>();
    received.add(msg);
    final id = msg['id'];
    final method = msg['method'];
    final params = (msg['params'] as Map?)?.cast<String, Object?>() ?? const {};
    if (method == 'session/create') {
      creates.add(params);
    } else if (method == 'session/send') {
      sends.add(params);
    } else if (method == 'session/answer') {
      answers.add(params);
    } else if (method == 'session/cancel') {
      cancelCount++;
    }
    if (id == null) return;
    switch (method) {
      case 'initialize':
        sendResult(id, {'protocolVersion': 2});
      case 'session/create':
        sendResult(id, {'ok': true});
      case 'session/prepare':
        sendResult(id, {'ok': true});
      case 'session/send':
        sendResult(id, {'ok': true});
      case 'session/answer':
        sendResult(id, {'ok': true});
      case 'session/cancel':
        sendResult(id, {'ok': true});
      case 'session/select':
        sendResult(id, {'ok': true});
      case 'session/dispose':
      case 'shutdown':
        sendResult(id, {'ok': true});
      default:
        sendResult(id, {'ok': true});
    }
  }

  @override
  Future<void> close() async {
    if (!_stdout.isClosed) await _stdout.close();
    if (!_stderr.isClosed) await _stderr.close();
    if (!_exit.isCompleted) _exit.complete(0);
  }
}

class _SessionDriver {
  _SessionDriver._(
    this.transport,
    this._channels,
    this._pluginId,
    this._createStartIndex,
  ) {
    _translator = ClaudeTranslator(emit: events.add, nextSeq: () => ++_seq);
    _sub = transport.messages.listen(_onMessage);
  }

  final ClaudeCodeTransport transport;
  final Map<String, _FakePluginChannel> _channels;
  final String _pluginId;
  final int _createStartIndex;
  late final ClaudeTranslator _translator;
  late final StreamSubscription<Map<String, Object?>> _sub;

  _FakePluginChannel get channel => _channels[_pluginId]!;

  int _seq = 0;
  int _ctrlSeq = 0;
  int _mcpSeq = 0;
  int _turnSeq = 0;
  bool _closed = false;

  final List<Map<String, Object?>> messages = [];
  final List<KernelEvent> events = [];
  final Map<String, Map<String, Object?>> _controlResponses = {};
  final List<({String eventName, String toolName, String filePath})> editHooks =
      [];
  final List<
    ({
      String requestId,
      String toolName,
      Map<String, Object?> input,
      List<Object?> permissionSuggestions,
      Map<String, Object?> rawRequest,
    })
  >
  permissionRequests = [];
  final List<String> sdkServerCalls = [];
  String? sessionId;

  Map<String, Object?> Function(String toolName, Map<String, Object?> input)?
  onCanUseTool;

  Map<String, Object?> get createParams {
    final ch = _channels[_pluginId];
    if (ch == null || ch.creates.length <= _createStartIndex) {
      throw StateError('session/create has not been received yet.');
    }
    return ch.creates.last;
  }

  String get instanceId => createParams['instanceId']! as String;

  Map<String, Map<String, Object?>> get mcpServersByName {
    final list = (createParams['mcpServers'] as List?) ?? const [];
    return {
      for (final raw in list)
        ((raw! as Map)['name']! as String): (raw).cast<String, Object?>(),
    };
  }

  void _onMessage(Map<String, Object?> msg) {
    messages.add(msg);
    if (msg['type'] == 'system' && msg['subtype'] == 'init') {
      sessionId ??= msg['session_id'] as String?;
    }
    if (msg['type'] == 'control_response') {
      final resp = (msg['response']! as Map).cast<String, Object?>();
      final id = resp['request_id'] as String?;
      if (id != null) _controlResponses[id] = resp;
      return;
    }
    if (msg['type'] == 'control_request') {
      final reqId = msg['request_id']! as String;
      final req = (msg['request']! as Map).cast<String, Object?>();
      final subtype = req['subtype'] as String?;
      if (subtype == 'hook_callback') {
        final input =
            (req['input'] as Map?)?.cast<String, Object?>() ?? const {};
        final toolInput =
            (input['tool_input'] as Map?)?.cast<String, Object?>() ?? const {};
        editHooks.add((
          eventName: '${input['hook_event_name'] ?? ''}',
          toolName: '${input['tool_name'] ?? ''}',
          filePath: '${toolInput['file_path'] ?? ''}',
        ));
        _respondControl(reqId, const {});
      } else if (subtype == 'can_use_tool') {
        final toolName = '${req['tool_name'] ?? ''}';
        final input =
            (req['input'] as Map?)?.cast<String, Object?>() ?? const {};
        final suggestions =
            (req['permission_suggestions'] as List?)?.cast<Object?>() ??
            const <Object?>[];
        permissionRequests.add((
          requestId: reqId,
          toolName: toolName,
          input: input,
          permissionSuggestions: suggestions,
          rawRequest: req,
        ));
        final decision =
            onCanUseTool?.call(toolName, input) ??
            {'behavior': 'allow', 'updatedInput': input};
        _respondControl(reqId, decision);
      } else if (subtype == 'mcp_message') {
        final serverName = '${req['server_name'] ?? ''}';
        sdkServerCalls.add(serverName);
        final inner = (req['message']! as Map).cast<String, Object?>();
        _respondControl(reqId, {
          'mcp_response': {
            'jsonrpc': '2.0',
            'id': inner['id'],
            'result': switch (inner['method']) {
              'initialize' => {
                'protocolVersion': '2024-11-05',
                'capabilities': {'tools': <String, Object?>{}},
                'serverInfo': {'name': serverName, 'version': '1.0.0'},
              },
              'tools/list' => {
                'tools': [
                  {'name': 'sdk_ping', 'description': 'Desktop SDK ping'},
                ],
              },
              _ => const {'ok': true},
            },
          },
        });
      } else {
        _respondControl(reqId, const {});
      }
      return;
    }
    _translator.translate(msg);
  }

  void _respondControl(String requestId, Map<String, Object?> payload) {
    transport.write({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': requestId,
        'response': payload,
      },
    });
  }

  Future<Map<String, Object?>> control(
    String subtype, [
    Map<String, Object?> extra = const {},
  ]) async {
    final id = 'ctrl-${++_ctrlSeq}';
    transport.write({
      'type': 'control_request',
      'request_id': id,
      'request': {'subtype': subtype, ...extra},
    });
    await until(
      () => _controlResponses.containsKey(id),
      timeout: const Duration(seconds: 15),
    );
    final resp = _controlResponses.remove(id)!;
    if (resp['subtype'] != 'success') {
      throw StateError('control_request $subtype failed: $resp');
    }
    return ((resp['response'] as Map?) ?? const {}).cast<String, Object?>();
  }

  Future<void> initialize({
    List<String> sdkMcpServers = const ['baocode'],
    bool withEditHooks = true,
  }) async {
    await control('initialize', {
      'sdkMcpServers': sdkMcpServers,
      if (withEditHooks)
        'hooks': {
          'PreToolUse': [
            {
              'hookCallbackIds': ['cb-pre'],
            },
          ],
          'PostToolUse': [
            {
              'hookCallbackIds': ['cb-post'],
            },
          ],
        },
    });
  }

  Future<void> setPermissionMode(String mode) =>
      control('set_permission_mode', {'mode': mode});

  Future<void> interrupt() => control('interrupt');

  Future<Map<String, Object?>> sendUserAndWaitTurn(String text) async {
    final beforeSends = _channels[_pluginId]?.sends.length ?? 0;
    final uuid = 'u-${DateTime.now().microsecondsSinceEpoch}-${++_turnSeq}';
    transport.write({
      'type': 'user',
      'uuid': uuid,
      'message': {'role': 'user', 'content': text},
    });
    await until(
      () =>
          (_channels[_pluginId]?.creates.length ?? 0) > _createStartIndex &&
          (_channels[_pluginId]?.sends.length ?? 0) > beforeSends,
      timeout: const Duration(seconds: 15),
    );
    return channel.sends.last;
  }

  Future<void> finishTurn(
    String turnId, {
    String? assistantText,
    bool interrupted = false,
  }) async {
    final beforeResults = messages.where((m) => m['type'] == 'result').length;
    if (assistantText != null) {
      channel.emitEvent(instanceId, {
        'type': 'itemCompleted',
        'id': 'txt-$turnId',
        'item': {'t': 'text', 'text': assistantText, 'finalReply': true},
      });
    }
    channel.emitEvent(instanceId, {
      'type': 'turnEnded',
      'turnId': turnId,
      'interrupted': interrupted,
    });
    await until(
      () => messages.where((m) => m['type'] == 'result').length > beforeResults,
      timeout: const Duration(seconds: 15),
    );
  }

  Future<Map<String, Object?>> callMcp(
    String serverName,
    String method, [
    Map<String, Object?> params = const {},
    Object? id,
  ]) async {
    final entry = mcpServersByName[serverName];
    if (entry == null) {
      throw StateError(
        'MCP server "$serverName" not present in ${mcpServersByName.keys.toList()}',
      );
    }
    final reqId = id ?? ++_mcpSeq;
    return _postMcp(entry, {
      'jsonrpc': '2.0',
      'id': reqId,
      'method': method,
      'params': params,
    });
  }

  Future<void> notifyMcp(
    String serverName,
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final entry = mcpServersByName[serverName]!;
    await _postMcp(entry, {
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    }, expectBody: false);
  }

  Future<Map<String, Object?>> callTool(
    String name,
    Map<String, Object?> arguments, {
    String serverName = RemoteMcpServer.serverName,
    Object? id,
  }) async {
    final resp = await callMcp(serverName, 'tools/call', {
      'name': name,
      'arguments': arguments,
    }, id);
    expect(
      resp['error'],
      isNull,
      reason: 'Unexpected RPC error for $name: $resp',
    );
    return (resp['result']! as Map).cast<String, Object?>();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    transport.close();
    await transport.exited.timeout(const Duration(seconds: 15));
    await _sub.cancel();
  }
}

Future<Map<String, Object?>> _postMcp(
  Map<String, Object?> entry,
  Map<String, Object?> body, {
  bool expectBody = true,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(entry['url']! as String));
    req.headers.contentType = ContentType.json;
    final headers = (entry['headers'] as Map?)?.cast<String, String>() ?? {};
    for (final h in headers.entries) {
      req.headers.set(h.key, h.value);
    }
    final bytes = utf8.encode(jsonEncode(body));
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(const Duration(seconds: 60));
    final text = await utf8.decodeStream(resp);
    if (!expectBody) {
      expect(
        resp.statusCode,
        anyOf(HttpStatus.ok, HttpStatus.accepted, HttpStatus.noContent),
        reason: 'MCP notification failed (${resp.statusCode}): $text',
      );
      return const {};
    }
    expect(
      resp.statusCode,
      HttpStatus.ok,
      reason: 'MCP HTTP ${resp.statusCode}: $text',
    );
    return (jsonDecode(text) as Map).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

String _resultText(Map<String, Object?> result) {
  final content = (result['content'] as List?) ?? const [];
  final parts = <String>[];
  for (final raw in content) {
    final block = (raw! as Map).cast<String, Object?>();
    if (block['type'] == 'text' && block['text'] is String) {
      parts.add(block['text']! as String);
    }
  }
  return parts.join('\n');
}

List<Map<String, Object?>> _contentBlocks(Map<String, Object?> result) => [
  for (final raw in (result['content'] as List?) ?? const [])
    (raw! as Map).cast<String, Object?>(),
];

void main() {
  final setup = Platform.environment['BAOCODE_REMOTE_PLUGIN_E2E'];
  if (setup == null || setup.isEmpty) {
    test(
      'remote plugin MCP end to end',
      () {},
      skip: 'BAOCODE_REMOTE_PLUGIN_E2E is not set',
    );
    return;
  }

  final serverDir =
      Platform.environment['BAOCODE_REMOTE_SERVER_DIR'] ??
      p.join(setup, 'remote');
  String? readOptional(String envKey, String fileName) {
    final fromEnv = Platform.environment[envKey]?.trim();
    if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
    final file = File(p.join(setup, fileName));
    if (!file.existsSync()) return null;
    final value = file.readAsStringSync().trim();
    return value.isEmpty ? null : value;
  }

  final keyPath = p.join(setup, 'testkey');
  final bastionPortStr = readOptional(
    'BAOCODE_REMOTE_PLUGIN_E2E_BASTION_PORT',
    'bastion_port',
  );
  final bastionPort = bastionPortStr == null ? null : int.parse(bastionPortStr);
  final bastionContainer = readOptional(
    'BAOCODE_REMOTE_PLUGIN_E2E_BASTION_CONTAINER',
    'bastion_container',
  );
  final bastionKeyPath =
      Platform.environment['BAOCODE_REMOTE_PLUGIN_E2E_BASTION_KEY'] ??
      p.join(setup, 'bastionkey');
  final bastionUser =
      readOptional('BAOCODE_REMOTE_PLUGIN_E2E_BASTION_USER', 'bastion_user') ??
      'ops';
  final portStr = readOptional('BAOCODE_REMOTE_PLUGIN_E2E_PORT', 'port');
  final sshPort = bastionPort != null ? null : int.parse(portStr!);
  final container = readOptional(
    'BAOCODE_REMOTE_PLUGIN_E2E_CONTAINER',
    'container',
  )!;
  final repoRoot = Directory.current.path;

  final previousHosts = SshHosts.instance;
  final previousPortForwards = PortForwards.instance;
  final previousManager = KernelPluginManager.current;
  final previousPluginHost = RemotePluginHost.instance;
  final previousSkillsSetting = RemoteSkillsSetting.current;
  final previousDataDir = DataDirectory.current;
  final previousHttpOverrides = HttpOverrides.current;

  late Directory localTmp;
  late Directory desktopHome;
  late File knownHosts;
  late SshHosts hosts;
  late _RecordingPortForwards portForwards;
  late RemotePluginHost pluginHost;
  late IoKernelPluginManager manager;
  late Map<String, _FakePluginChannel> channels;
  late int totalLocalChannelStarts;

  Future<ProcessResult> dockerExec(
    String script, {
    String? user = _remoteUser,
    List<int>? stdinBytes,
    bool check = true,
    String? targetContainer,
  }) async {
    final args = [
      'exec',
      if (stdinBytes != null) '-i',
      if (user != null) ...['-u', user],
      targetContainer ?? container,
      'sh',
      '-lc',
      script,
    ];
    final proc = await Process.start('docker', args);
    if (stdinBytes != null) {
      proc.stdin.add(stdinBytes);
    }
    await proc.stdin.close();
    final stdoutFuture = utf8.decodeStream(proc.stdout);
    final stderrFuture = utf8.decodeStream(proc.stderr);
    final code = await proc.exitCode.timeout(const Duration(seconds: 30));
    final out = await stdoutFuture;
    final err = await stderrFuture;
    final res = ProcessResult(proc.pid, code, out, err);
    if (check && code != 0) {
      fail('docker exec failed ($code):\n$script\nstdout: $out\nstderr: $err');
    }
    return res;
  }

  Future<void> writeRemoteFile(String remotePath, List<int> bytes) async {
    final quoted = "'${remotePath.replaceAll("'", "'\\''")}'";
    final parent = "'${p.posix.dirname(remotePath).replaceAll("'", "'\\''")}'";
    await dockerExec('mkdir -p $parent && cat > $quoted', stdinBytes: bytes);
  }

  Future<void> writeRemoteText(String remotePath, String text) =>
      writeRemoteFile(remotePath, utf8.encode(text));

  Future<void> resetRemoteProj() async {
    await dockerExec(
      'rm -rf $_remoteProj && mkdir -p $_remoteProj && '
      'rm -f /tmp/e2e_child.pid /tmp/e2e_cancel.pid /tmp/e2e_notif.pid '
      '/tmp/e2e_bg.pid /tmp/e2e_bg2.pid /tmp/e2e_bg3.pid '
      '$_remoteHome/tilde_file.txt',
    );
  }

  Future<int> waitForPidFile(String remotePidFile) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final probe = await dockerExec(
        'test -s $remotePidFile && cat $remotePidFile',
        check: false,
      );
      if (probe.exitCode == 0 && '${probe.stdout}'.trim().isNotEmpty) {
        return int.parse('${probe.stdout}'.trim());
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('PID file $remotePidFile did not appear within timeout');
  }

  Future<void> expectPidDead(int childPid, {required String context}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline)) {
      final probe = await dockerExec('kill -0 $childPid', check: false);
      if (probe.exitCode != 0) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('Child PID $childPid survived $context');
  }

  Future<void> installFakePlugin(String id, String label) async {
    final pkg = Directory(p.join(localTmp.path, 'pkg-$id'))..createSync();
    File(p.join(pkg.path, 'src', 'index.ts'))
      ..createSync(recursive: true)
      ..writeAsStringSync('export default {};');
    File(p.join(pkg.path, 'package.json')).writeAsStringSync(
      jsonEncode({
        'name': id,
        'version': '0.1.0',
        'main': './src/index.ts',
        'baocode': {
          'type': 'kernel',
          'apiVersion': 2,
          'id': id,
          'label': label,
          // Deliberately false: verifies ALL enabled local plugins run on SSH.
          'supportsRemote': false,
        },
      }),
    );
    await manager.install(LocalPluginSource(pkg.path, link: true));
  }

  Future<_SessionDriver> startRemoteSession({
    String pluginId = _pluginAId,
    String cwd = _remoteProjUri,
    String? resume,
    String? permissionMode = 'bypassPermissions',
    List<String> sdkServers = const ['baocode'],
    List<String> directories = const [],
    bool persist = true,
    bool autoInitialize = true,
    bool bootstrap = true,
    bool withEditHooks = true,
  }) async {
    final existing = channels[pluginId];
    final startIdx = existing?.creates.length ?? 0;
    final transport = await startClaude(
      ClaudeLaunch(
        cwd: cwd,
        pluginId: pluginId,
        resume: resume,
        permissionMode: permissionMode,
        sdkServers: sdkServers,
        directories: directories,
        persist: persist,
      ),
    );
    final driver = _SessionDriver._(transport, channels, pluginId, startIdx);
    if (autoInitialize) {
      await driver.initialize(
        sdkMcpServers: sdkServers,
        withEditHooks: withEditHooks,
      );
    }
    if (bootstrap) {
      final send = await driver.sendUserAndWaitTurn('bootstrap');
      final turnId = (send['turn']! as Map)['id']! as String;
      driver.channel.emitEvent(driver.instanceId, {
        'type': 'turnStarted',
        'turnId': turnId,
      });
      await driver.finishTurn(turnId);
    }
    return driver;
  }

  setUpAll(() async {
    HttpOverrides.global = null;
    localTmp = await Directory.systemTemp.createTemp('bao-rp-e2e-');
    desktopHome = Directory(p.join(localTmp.path, 'desktop-home'))
      ..createSync(recursive: true);
    final dataDir = Directory(p.join(localTmp.path, 'data'))
      ..createSync(recursive: true);
    DataDirectory.current = DataDirectory(dataDir.path);

    // Decoy desktop-only MCP config & CLAUDE.md: must NEVER leak into remote sessions.
    File(p.join(desktopHome.path, 'CLAUDE.md'))
        .writeAsStringSync('DESKTOP_DECOY_CLAUDE_MD');
    File(p.join(desktopHome.path, '.claude.json')).writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'desktop-decoy': {'type': 'http', 'url': 'http://127.0.0.1:1/decoy'},
        },
      }),
    );

    final basePath = Platform.environment['PATH'] ?? '/usr/bin:/bin';
    ClaudeEnvironment.use({
      'HOME': desktopHome.path,
      'CLAUDE_CONFIG_DIR': p.join(desktopHome.path, '.claude'),
      'PATH': basePath,
    });
    RemoteSkillsSetting.current = () => false;

    knownHosts = File(p.join(localTmp.path, 'known_hosts'));
    final isolatedConf = File(p.join(localTmp.path, 'isolated.conf'))
      ..writeAsStringSync(
        'Host *\n'
        '  UserKnownHostsFile "${knownHosts.path}"\n'
        '  GlobalKnownHostsFile /dev/null\n'
        '  StrictHostKeyChecking accept-new\n',
      );
    hosts = SshHosts(
      passwords: SshPasswords(secrets: MemorySecretStore()),
      configFile: p.join(localTmp.path, 'ssh_config'),
      configIncludes: [isolatedConf.path],
    );
    hosts.passwords.ask = (prompt, {required keepable}) async {
      fail('Unexpected SSH prompt for key-only host: ${prompt.text}');
    };
    hosts.savedServers = () => bastionPort != null
        ? {
            _bastionAlias: SshServer(
              hostName: '127.0.0.1',
              port: bastionPort,
              user: bastionUser,
              auth: SshAuth.key,
              identityFile: bastionKeyPath,
            ),
            _hostAlias: SshServer(
              hostName: 'inner',
              user: _remoteUser,
              auth: SshAuth.key,
              identityFile: keyPath,
              jump: _bastionAlias,
            ),
          }
        : {
            _hostAlias: SshServer(
              hostName: '127.0.0.1',
              port: sshPort!,
              user: _remoteUser,
              auth: SshAuth.key,
              identityFile: keyPath,
            ),
          };
    SshHosts.instance = hosts;
    portForwards = _RecordingPortForwards(hosts: hosts);
    PortForwards.instance = portForwards;

    final runtimeDir = Directory(p.join(localTmp.path, 'runtime'))
      ..createSync();
    for (final name in ['runner.js', 'sdk.js', 'acp.js']) {
      File(p.join(runtimeDir.path, name)).writeAsStringSync('');
    }
    final runtimeAssets = _FakeRuntimeAssets(
      KernelHostRuntimePaths(
        directory: runtimeDir.path,
        version: 'e2e',
        runnerPath: p.join(runtimeDir.path, 'runner.js'),
        sdkPath: p.join(runtimeDir.path, 'sdk.js'),
        acpPath: p.join(runtimeDir.path, 'acp.js'),
      ),
    );

    channels = {};
    totalLocalChannelStarts = 0;
    manager = IoKernelPluginManager(
      secrets: MemorySecretStore(),
      kernelsDir: p.join(localTmp.path, 'kernels'),
      dataDir: p.join(localTmp.path, 'pdata'),
      logsDir: p.join(localTmp.path, 'plogs'),
      runtimeAssets: runtimeAssets,
      environment: () async => {
        'HOME': desktopHome.path,
        'CLAUDE_CONFIG_DIR': p.join(desktopHome.path, '.claude'),
        'PATH': basePath,
      },
      channelFactoryFor: (id) => (_) async {
        totalLocalChannelStarts++;
        final ch = _FakePluginChannel(id);
        channels[id] = ch;
        return ch;
      },
    );
    await manager.initialize();
    await installFakePlugin(_pluginAId, 'E2E Plugin A');
    await installFakePlugin(_pluginBId, 'E2E Plugin B');

    pluginHost = RemotePluginHost(hosts: hosts, runtimeAssets: runtimeAssets);
    manager.remoteBridge = pluginHost;
    RemotePluginHost.instance = pluginHost;
    KernelPluginManager.current = manager;
  });

  tearDownAll(() async {
    KernelPluginManager.current = previousManager;
    RemotePluginHost.instance = previousPluginHost;
    RemoteSkillsSetting.current = previousSkillsSetting;
    SshHosts.instance = previousHosts;
    PortForwards.instance = previousPortForwards;
    DataDirectory.current = previousDataDir;
    ClaudeEnvironment.use(null);
    HttpOverrides.global = previousHttpOverrides;
    await manager.disposeAll().catchError((Object _) {});
    manager.dispose();
    await pluginHost.dispose().catchError((Object _) {});
    await hosts.closeAll().catchError((Object _) {});
    if (localTmp.existsSync()) {
      await localTmp.delete(recursive: true).catchError((Object _) => localTmp);
    }
  });

  setUp(() async {
    portForwards.notices.clear();
    await resetRemoteProj();
  });

  test('1. real SSH key connect & auto-deploy of freshly compiled baocode-server', () async {
    final expectedVersion = File(p.join(serverDir, 'VERSION'))
        .readAsStringSync()
        .trim();
    expect(expectedVersion, isNotEmpty);

    final sshClient = await hosts[_hostAlias].reconnect();
    expect(sshClient.hello, isNotNull);
    expect(sshClient.hello!.home, _remoteHome);
    expect(sshClient.hello!.platform.os, 'linux');
    expect(sshClient.hello!.platform.arch, anyOf('arm64', 'x64'));
    expect(knownHosts.existsSync(), isTrue);
    final known = knownHosts.readAsStringSync();
    if (bastionPort != null) {
      expect(known, contains('[127.0.0.1]:$bastionPort'));
      expect(known, contains('inner'));

      final innerPorts = await Process.run('docker', ['port', container]);
      expect(innerPorts.exitCode, 0);
      expect('${innerPorts.stdout}'.trim(), isEmpty);

      if (bastionContainer != null) {
        final bastionCheck = await dockerExec(
          'test ! -e /home/$bastionUser/.baocode-server && ! id -u $_remoteUser >/dev/null 2>&1 && echo CLEAN',
          user: null,
          targetContainer: bastionContainer,
        );
        expect('${bastionCheck.stdout}'.trim(), 'CLEAN');
      }
    } else {
      expect(known, contains('[127.0.0.1]:$sshPort'));
    }

    final deployed =
        '$_remoteHome/.baocode-server/$expectedVersion/baocode-server';
    final stat = await dockerExec('test -x "$deployed" && echo OK');
    expect('${stat.stdout}'.trim(), 'OK');
  }, timeout: _e2eTimeout);

  test('2. Read text: line numbers, offset/limit, >256KB guard, long line, dedup, EISDIR, sibling suggest, binary, ~ expansion, PDF', () async {
    await writeRemoteText(
      '$_remoteProj/notes.txt',
      [for (var i = 1; i <= 10; i++) 'line-$i'].join('\n'),
    );
    await writeRemoteText(
      '$_remoteProj/huge.txt',
      'a' * (ReadTool.maxBytes + 40 * 1024),
    );
    await writeRemoteText(
      '$_remoteProj/longline.txt',
      'START_${'Z' * 2500}_END',
    );
    await writeRemoteFile('$_remoteProj/data.bin', <int>[
      0x7f,
      0x45,
      0x4c,
      0x46,
      0x00,
      0x01,
      0x02,
      0x00,
      0xde,
      0xad,
    ]);
    await writeRemoteText('$_remoteHome/tilde_file.txt', 'FROM_TILDE_HOME');
    await writeRemoteFile('$_remoteProj/sample.pdf', _minimalPdfBytes());

    final session = await startRemoteSession();
    addTearDown(session.close);

    // initialize & tools/list on `remote` MCP endpoint.
    final init = await session.callMcp(
      RemoteMcpServer.serverName,
      'initialize',
      {
        'protocolVersion': '2024-11-05',
        'capabilities': const <String, Object?>{},
        'clientInfo': const {'name': 'e2e-test', 'version': '1.0.0'},
      },
    );
    expect(
      (init['result']! as Map)['serverInfo'],
      containsPair('name', 'baocode-remote'),
    );
    await session.notifyMcp(
      RemoteMcpServer.serverName,
      'notifications/initialized',
    );

    final listed = await session.callMcp(
      RemoteMcpServer.serverName,
      'tools/list',
    );
    final toolNames = [
      for (final t in ((listed['result']! as Map)['tools']! as List))
        (t! as Map)['name']! as String,
    ];
    expect(
      toolNames,
      unorderedEquals(['Read', 'Edit', 'Write', 'Bash', 'TaskStop']),
    );

    // Legacy lowercase `bash` and removed `strReplace` are rejected.
    final legacyBash = await session.callTool('bash', {'command': 'echo no'});
    expect(legacyBash['isError'], isTrue);
    final legacyEdit = await session.callTool('strReplace', {
      'file_path': 'notes.txt',
      'old_string': 'line-1',
      'new_string': 'nope',
    });
    expect(legacyEdit['isError'], isTrue);

    // Line numbers & offset/limit.
    final partial = await session.callTool('Read', {
      'file_path': 'notes.txt',
      'offset': 3,
      'limit': 2,
    });
    expect(partial['isError'], isNot(isTrue));
    final partialText = _resultText(partial);
    expect(partialText, contains('3\tline-3'));
    expect(partialText, contains('4\tline-4'));
    expect(partialText, isNot(contains('5\tline-5')));

    // Unchanged re-read dedup.
    final dedup = await session.callTool('Read', {
      'file_path': 'notes.txt',
      'offset': 3,
      'limit': 2,
    });
    expect(dedup['isError'], isNot(isTrue));
    expect(_resultText(dedup), contains(ReadTool.unchanged));

    // >256KB whole-file guard.
    final huge = await session.callTool('Read', {'file_path': 'huge.txt'});
    expect(huge['isError'], isTrue);
    expect(_resultText(huge), contains('256KB'));

    // Long line truncation (~2000 chars).
    final longLine = await session.callTool('Read', {
      'file_path': 'longline.txt',
    });
    expect(longLine['isError'], isNot(isTrue));
    final longText = _resultText(longLine);
    expect(longText, contains('START_'));
    expect(longText, isNot(contains('_END')));
    expect(longText.length, lessThan(2400));

    // EISDIR on directory.
    final dirRead = await session.callTool('Read', {'file_path': _remoteProj});
    expect(dirRead['isError'], isTrue);
    expect(_resultText(dirRead), contains('EISDIR'));

    // Not-found sibling suggestion (same stem `notes`).
    final missing = await session.callTool('Read', {'file_path': 'notes.md'});
    expect(missing['isError'], isTrue);
    expect(_resultText(missing), contains('notes.txt'));

    // Binary rejection.
    final binary = await session.callTool('Read', {'file_path': 'data.bin'});
    expect(binary['isError'], isTrue);
    expect(_resultText(binary).toLowerCase(), contains('binary'));

    // `~` expansion.
    final tilde = await session.callTool('Read', {
      'file_path': '~/tilde_file.txt',
    });
    expect(tilde['isError'], isNot(isTrue));
    expect(_resultText(tilde), contains('FROM_TILDE_HOME'));

    // PDF Read with pages (uses poppler-utils installed in the container).
    final pdf = await session.callTool('Read', {
      'file_path': 'sample.pdf',
      'pages': '1',
    });
    expect(pdf['isError'], isNot(isTrue));
    final pdfBlocks = _contentBlocks(pdf);
    expect(
      pdfBlocks.any((b) => b['type'] == 'image' || b['type'] == 'text'),
      isTrue,
    );
  }, timeout: _e2eTimeout);

  test('3. Read real image: small PNG + oversized 2600x1300 PNG resized on remote and emitted on normalized Read tool result', () async {
    final smallImg = img.Image(width: 120, height: 80);
    img.fill(smallImg, color: img.ColorRgb8(20, 120, 220));
    await writeRemoteFile('$_remoteProj/small.png', img.encodePng(smallImg));

    final bigImg = img.Image(width: 2600, height: 1300);
    img.fill(bigImg, color: img.ColorRgb8(200, 50, 80));
    await writeRemoteFile('$_remoteProj/big.png', img.encodePng(bigImg));

    final session = await startRemoteSession();
    addTearDown(session.close);

    // Small PNG via MCP HTTP endpoint.
    final smallRes = await session.callTool('Read', {'file_path': 'small.png'});
    expect(smallRes['isError'], isNot(isTrue));
    final smallBlocks = _contentBlocks(smallRes);
    final smallImageBlock = smallBlocks.firstWhere(
      (b) => b['type'] == 'image',
      orElse: () => fail('Expected image block for small.png: $smallBlocks'),
    );
    expect(smallImageBlock['mimeType'], 'image/png');
    final decodedSmall = img.decodePng(
      base64Decode(smallImageBlock['data']! as String),
    );
    expect(decodedSmall, isNotNull);
    expect(decodedSmall!.width, 120);
    expect(decodedSmall.height, 80);

    // Oversized 2600x1300 PNG inside a full fake-plugin turn to verify
    // PluginClaudeTransport + ClaudeTranslator normalization & image attachment.
    final sendParams = await session.sendUserAndWaitTurn('Inspect big.png');
    final turnId = (sendParams['turn']! as Map)['id']! as String;
    session.channel.emitEvent(session.instanceId, {
      'type': 'turnStarted',
      'turnId': turnId,
    });
    const callId = 'call-read-big';
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemUpserted',
      'id': 'item-big',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Read',
        'target': 'big.png',
        'callId': callId,
        'status': 'running',
        'input': {'file_path': 'big.png'},
      },
    });

    final bigRes = await session.callTool('Read', {'file_path': 'big.png'});
    expect(bigRes['isError'], isNot(isTrue));
    final bigBlocks = _contentBlocks(bigRes);
    final bigImageBlock = bigBlocks.firstWhere(
      (b) => b['type'] == 'image',
      orElse: () => fail('Expected image block for big.png: $bigBlocks'),
    );
    expect(bigImageBlock['mimeType'], 'image/png');
    final decodedBig = img.decodePng(
      base64Decode(bigImageBlock['data']! as String),
    );
    expect(decodedBig, isNotNull);
    expect(decodedBig!.width, lessThanOrEqualTo(2000));
    expect(decodedBig.height, lessThanOrEqualTo(2000));
    expect(decodedBig.width, 2000);
    expect(decodedBig.height, 1000);

    // Resize coordinate note present as text block.
    final noteText = _resultText(bigRes).toLowerCase();
    expect(
      noteText,
      anyOf(
        contains('2600'),
        contains('resiz'),
        contains('scale'),
        contains('coordinate'),
      ),
      reason: 'Expected resize coordinate note in big.png response: $bigBlocks',
    );

    // Simulate a plugin omitting images on itemCompleted — side-channel must attach it.
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemCompleted',
      'id': 'item-big',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Read',
        'target': 'big.png',
        'callId': callId,
        'status': 'succeeded',
        'input': {'file_path': 'big.png'},
        'output': _resultText(bigRes),
      },
    });
    await session.finishTurn(turnId, assistantText: 'Looks good.');

    // Verify PluginClaudeTransport normalized tool_use to Read and emitted image block.
    final hasReadToolUse = session.messages.any((m) {
      if (m['type'] != 'assistant') return false;
      final content = ((m['message'] as Map?)?['content'] as List?) ?? const [];
      return content.any(
        (b) => (b as Map)['type'] == 'tool_use' && b['name'] == 'Read',
      );
    });
    expect(hasReadToolUse, isTrue, reason: 'Expected normalized Read tool_use');

    final hasImageToolResult = session.messages.any((m) {
      if (m['type'] != 'user') return false;
      final content = ((m['message'] as Map?)?['content'] as List?) ?? const [];
      for (final raw in content) {
        final b = (raw as Map);
        if (b['type'] != 'tool_result') continue;
        final inner = b['content'];
        if (inner is List && inner.any((c) => (c as Map)['type'] == 'image')) {
          return true;
        }
      }
      return false;
    });
    expect(
      hasImageToolResult,
      isTrue,
      reason: 'Expected image block on Read tool_result',
    );

    // Verify ClaudeTranslator emitted a normalized Read ToolCallItem with the image.
    final readItemsWithImages = <ToolCallItem>[];
    for (final ev in session.events) {
      final item = switch (ev) {
        ItemUpserted(:final item) => item,
        ItemCompleted(:final item) => item,
        _ => null,
      };
      if (item is ToolCallItem &&
          item.kind == ToolKind.read &&
          item.images.isNotEmpty) {
        readItemsWithImages.add(item);
      }
    }
    expect(readItemsWithImages, isNotEmpty);
    final translatedImg = img.decodePng(
      readItemsWithImages.last.images.first.bytes,
    );
    expect(translatedImg, isNotNull);
    expect(translatedImg!.width, lessThanOrEqualTo(2000));
  }, timeout: _e2eTimeout);

  test('4. Edit: unread, stale, exact, replace_all, CRLF, create with parents, structuredPatch + hooks, verified in Docker', () async {
    await writeRemoteText('$_remoteProj/app.txt', 'hello world\nfoo bar\n');
    await writeRemoteText('$_remoteProj/dup.txt', 'x=1\nx=1\nx=2\n');
    await writeRemoteFile(
      '$_remoteProj/crlf.txt',
      utf8.encode('alpha\r\nbeta\r\ngamma\r\n'),
    );

    final session = await startRemoteSession(withEditHooks: true);
    addTearDown(session.close);

    // Reject unread file.
    final unread = await session.callTool('Edit', {
      'file_path': 'app.txt',
      'old_string': 'world',
      'new_string': 'docker',
    });
    expect(unread['isError'], isTrue);
    expect(
      session.editHooks.where((h) => h.eventName == 'PostToolUse'),
      isEmpty,
    );

    // Read, then externally modify + advance mtime → stale rejection.
    expect(
      (await session.callTool('Read', {'file_path': 'app.txt'}))['isError'],
      isNot(isTrue),
    );
    await dockerExec(
      'printf "hello external\\nfoo bar\\n" > $_remoteProj/app.txt && '
      'touch -d "+2 seconds" $_remoteProj/app.txt',
    );
    final stale = await session.callTool('Edit', {
      'file_path': 'app.txt',
      'old_string': 'world',
      'new_string': 'docker',
    });
    expect(stale['isError'], isTrue);

    // Re-read and perform exact replace inside a plugin turn to check
    // structuredPatch, originalFile, ClaudeTranslator CodeDiffItem, and hooks.
    expect(
      (await session.callTool('Read', {'file_path': 'app.txt'}))['isError'],
      isNot(isTrue),
    );
    session.editHooks.clear();

    final sendParams = await session.sendUserAndWaitTurn('Edit app.txt');
    final turnId = (sendParams['turn']! as Map)['id']! as String;
    session.channel.emitEvent(session.instanceId, {
      'type': 'turnStarted',
      'turnId': turnId,
    });
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemUpserted',
      'id': 'item-edit',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Edit',
        'target': 'app.txt',
        'callId': 'call-edit-1',
        'status': 'running',
        'input': {
          'file_path': 'app.txt',
          'old_string': 'external',
          'new_string': 'docker',
        },
      },
    });
    final replaced = await session.callTool('Edit', {
      'file_path': 'app.txt',
      'old_string': 'external',
      'new_string': 'docker',
    });
    expect(replaced['isError'], isNot(isTrue), reason: '$replaced');
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemCompleted',
      'id': 'item-edit',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Edit',
        'target': 'app.txt',
        'callId': 'call-edit-1',
        'status': 'succeeded',
        'input': {
          'file_path': 'app.txt',
          'old_string': 'external',
          'new_string': 'docker',
        },
        'output': _resultText(replaced),
      },
    });
    await session.finishTurn(turnId, assistantText: 'Updated app.txt.');

    // beforeEdit / afterEdit hooks fired with the resolved remote path.
    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PreToolUse' && h.filePath == '$_remoteProj/app.txt',
      ),
      isTrue,
      reason: 'Missing PreToolUse hook: ${session.editHooks}',
    );
    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PostToolUse' &&
            h.filePath == '$_remoteProj/app.txt',
      ),
      isTrue,
      reason: 'Missing PostToolUse hook: ${session.editHooks}',
    );

    // structuredPatch & originalFile on emitted tool_use_result.
    final editUserMsg = session.messages.firstWhere(
      (m) =>
          m['type'] == 'user' &&
          m['tool_use_result'] is Map &&
          (m['tool_use_result']! as Map)['structuredPatch'] is List,
      orElse: () => fail('Expected tool_use_result with structuredPatch'),
    );
    final tur = (editUserMsg['tool_use_result']! as Map)
        .cast<String, Object?>();
    expect((tur['structuredPatch']! as List), isNotEmpty);
    expect(tur['originalFile'], 'hello external\nfoo bar\n');

    expect(
      session.events.any((e) => e is ItemUpserted && e.item is CodeDiffItem),
      isTrue,
      reason: 'Expected CodeDiffItem from ClaudeTranslator',
    );
    expect(
      session.events.any((e) => e is FileEdited),
      isTrue,
      reason: 'Expected FileEdited from ClaudeTranslator',
    );

    // replace_all.
    expect(
      (await session.callTool('Read', {'file_path': 'dup.txt'}))['isError'],
      isNot(isTrue),
    );
    final repAll = await session.callTool('Edit', {
      'file_path': 'dup.txt',
      'old_string': 'x=1',
      'new_string': 'x=9',
      'replace_all': true,
    });
    expect(repAll['isError'], isNot(isTrue));

    // Preserve CRLF (\r\n).
    expect(
      (await session.callTool('Read', {'file_path': 'crlf.txt'}))['isError'],
      isNot(isTrue),
    );
    final crlfRes = await session.callTool('Edit', {
      'file_path': 'crlf.txt',
      'old_string': 'beta',
      'new_string': 'BETA',
    });
    expect(crlfRes['isError'], isNot(isTrue));

    // Create new file with missing nested parent directories when old_string == ''.
    final created = await session.callTool('Edit', {
      'file_path': 'nested/a/b/created.txt',
      'old_string': '',
      'new_string': 'brand new file\n',
    });
    expect(created['isError'], isNot(isTrue));

    // Verify exact final bytes directly inside Docker.
    final check = await dockerExec(
      'python3 -c \'import json; '
      'read=lambda p: open(p,"rb").read().decode("latin1"); '
      'print(json.dumps({'
      '"app": read("$_remoteProj/app.txt"),'
      '"dup": read("$_remoteProj/dup.txt"),'
      '"crlf": read("$_remoteProj/crlf.txt"),'
      '"created": read("$_remoteProj/nested/a/b/created.txt")'
      '}))\'',
    );
    final files = (jsonDecode('${check.stdout}'.trim()) as Map)
        .cast<String, String>();
    expect(files['app'], 'hello docker\nfoo bar\n');
    expect(files['dup'], 'x=9\nx=9\nx=2\n');
    expect(files['crlf'], 'alpha\r\nBETA\r\ngamma\r\n');
    expect(files['created'], 'brand new file\n');
  }, timeout: _e2eTimeout);

  test('4b. Write: create with nested parents, reject unread/stale existing, overwrite after Read with structuredPatch + hooks, verified in Docker', () async {
    await writeRemoteText('$_remoteProj/existing.txt', 'old-1\nold-2\n');

    final session = await startRemoteSession(withEditHooks: true);
    addTearDown(session.close);

    // Create a new file with missing nested parent dirs inside a plugin turn.
    session.editHooks.clear();
    final sendCreate = await session.sendUserAndWaitTurn('Create new file');
    final createTurnId = (sendCreate['turn']! as Map)['id']! as String;
    session.channel.emitEvent(session.instanceId, {
      'type': 'turnStarted',
      'turnId': createTurnId,
    });
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemUpserted',
      'id': 'item-write-new',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Write',
        'target': 'written/nested/new.txt',
        'callId': 'call-write-new',
        'status': 'running',
        'input': {
          'file_path': 'written/nested/new.txt',
          'content': 'created-line-1\ncreated-line-2\n',
        },
      },
    });
    final writeNew = await session.callTool('Write', {
      'file_path': 'written/nested/new.txt',
      'content': 'created-line-1\ncreated-line-2\n',
    });
    expect(writeNew['isError'], isNot(isTrue), reason: '$writeNew');
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemCompleted',
      'id': 'item-write-new',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Write',
        'target': 'written/nested/new.txt',
        'callId': 'call-write-new',
        'status': 'succeeded',
        'input': {
          'file_path': 'written/nested/new.txt',
          'content': 'created-line-1\ncreated-line-2\n',
        },
        'output': _resultText(writeNew),
      },
    });
    await session.finishTurn(createTurnId, assistantText: 'Created.');

    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PreToolUse' &&
            h.filePath == '$_remoteProj/written/nested/new.txt',
      ),
      isTrue,
      reason: 'Missing PreToolUse hook on Write create: ${session.editHooks}',
    );
    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PostToolUse' &&
            h.filePath == '$_remoteProj/written/nested/new.txt',
      ),
      isTrue,
      reason: 'Missing PostToolUse hook on Write create: ${session.editHooks}',
    );
    expect(
      session.events.any((e) => e is ItemUpserted && e.item is CodeDiffItem),
      isTrue,
      reason: 'Expected CodeDiffItem for Write create',
    );
    expect(
      session.events.any((e) => e is FileEdited),
      isTrue,
      reason: 'Expected FileEdited for Write create',
    );

    // Reject unread existing file (no PostToolUse hook).
    session.editHooks.clear();
    final unreadWrite = await session.callTool('Write', {
      'file_path': 'existing.txt',
      'content': 'should-fail\n',
    });
    expect(unreadWrite['isError'], isTrue);
    expect(
      session.editHooks.where((h) => h.eventName == 'PostToolUse'),
      isEmpty,
    );

    // Read, externally modify + advance mtime → reject stale Write.
    expect(
      (await session.callTool('Read', {
        'file_path': 'existing.txt',
      }))['isError'],
      isNot(isTrue),
    );
    await dockerExec(
      'printf "ext-1\\next-2\\n" > $_remoteProj/existing.txt && '
      'touch -d "+2 seconds" $_remoteProj/existing.txt',
    );
    final staleWrite = await session.callTool('Write', {
      'file_path': 'existing.txt',
      'content': 'stale-overwrite\n',
    });
    expect(staleWrite['isError'], isTrue);

    // Re-read, then overwrite inside a plugin turn → structuredPatch + hooks.
    expect(
      (await session.callTool('Read', {
        'file_path': 'existing.txt',
      }))['isError'],
      isNot(isTrue),
    );
    session.editHooks.clear();
    final msgStart = session.messages.length;
    final sendOver = await session.sendUserAndWaitTurn('Overwrite existing');
    final overTurnId = (sendOver['turn']! as Map)['id']! as String;
    session.channel.emitEvent(session.instanceId, {
      'type': 'turnStarted',
      'turnId': overTurnId,
    });
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemUpserted',
      'id': 'item-write-over',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Write',
        'target': 'existing.txt',
        'callId': 'call-write-over',
        'status': 'running',
        'input': {'file_path': 'existing.txt', 'content': 'ext-1\nupdated-2\n'},
      },
    });
    final writeOver = await session.callTool('Write', {
      'file_path': 'existing.txt',
      'content': 'ext-1\nupdated-2\n',
    });
    expect(writeOver['isError'], isNot(isTrue), reason: '$writeOver');
    session.channel.emitEvent(session.instanceId, {
      'type': 'itemCompleted',
      'id': 'item-write-over',
      'item': {
        't': 'tool',
        'kind': 'mcp',
        'tool': 'mcp__remote__Write',
        'target': 'existing.txt',
        'callId': 'call-write-over',
        'status': 'succeeded',
        'input': {'file_path': 'existing.txt', 'content': 'ext-1\nupdated-2\n'},
        'output': _resultText(writeOver),
      },
    });
    await session.finishTurn(overTurnId, assistantText: 'Overwritten.');

    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PreToolUse' &&
            h.filePath == '$_remoteProj/existing.txt',
      ),
      isTrue,
    );
    expect(
      session.editHooks.any(
        (h) =>
            h.eventName == 'PostToolUse' &&
            h.filePath == '$_remoteProj/existing.txt',
      ),
      isTrue,
    );
    final overUserMsg = session.messages
        .skip(msgStart)
        .firstWhere(
          (m) =>
              m['type'] == 'user' &&
              m['tool_use_result'] is Map &&
              (m['tool_use_result']! as Map)['structuredPatch'] is List,
          orElse: () =>
              fail('Expected Write tool_use_result with structuredPatch'),
        );
    final overTur = (overUserMsg['tool_use_result']! as Map)
        .cast<String, Object?>();
    expect(overTur['structuredPatch']! as List, isNotEmpty);
    expect(overTur['originalFile'], 'ext-1\next-2\n');

    // Verify raw bytes inside Docker.
    final check = await dockerExec(
      'python3 -c \'import json; '
      'read=lambda p: open(p,"rb").read().decode("latin1"); '
      'print(json.dumps({'
      '"new": read("$_remoteProj/written/nested/new.txt"),'
      '"existing": read("$_remoteProj/existing.txt")'
      '}))\'',
    );
    final files = (jsonDecode('${check.stdout}'.trim()) as Map)
        .cast<String, String>();
    expect(files['new'], 'created-line-1\ncreated-line-2\n');
    expect(files['existing'], 'ext-1\nupdated-2\n');
  }, timeout: _e2eTimeout);

  if (Platform.environment['BAOCODE_PLUGINS_CATALOG'] case final path?) {
    test(
      'remote command proxy on a real host with the catalog tool installed',
      () async {
        final catalog = CatalogEntry.parseList(
          jsonDecode(File(path).readAsStringSync()) as List,
        );
        final entry = catalog.singleWhere((e) => e.id == 'rtk');
        final spec = ToolSpec.parse(entry.tool)!;
        final client = await hosts[_hostAlias].ready;
        expect(await RemoteCommandProxy.find(client, 'codex'), isNull);
        ToolPlugins.remoteTools[entry.id] = spec;
        addTearDown(() => ToolPlugins.remoteTools.remove(entry.id));
        expect(await RemoteCommandProxy.find(client, 'claude-code'), isNotNull);
        expect(await RemoteCommandProxy.find(client, 'other'), isNull);
        if (Platform.environment['BAOCODE_TEST_MODEL_URL'] case final url?) {
          expect(Uri.parse(url).host, '127.0.0.1');
          final transport = await startClaude(
            ClaudeLaunch(
              cwd: _remoteProjUri,
              model: 'claude-sonnet-4-6',
              allowed: const ['Bash(ls /home)', 'Bash(rtk ls /home)'],
              persist: false,
              env: {
                'ANTHROPIC_BASE_URL': url,
                'ANTHROPIC_API_KEY': 'fixture',
                'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC': '1',
              },
            ),
          );
          addTearDown(transport.close);
          final messages = <Map<String, Object?>>[];
          final done = transport.messages
              .map((m) {
                messages.add(m);
                return m;
              })
              .firstWhere((m) => m['type'] == 'result');
          transport.write({
            'type': 'user',
            'uuid': '0dc2682b-d497-4296-a943-5f4c0f444f98',
            'session_id': '',
            'parent_tool_use_id': null,
            'message': {'role': 'user', 'content': 'List /home.'},
          });
          final result = await done.timeout(const Duration(seconds: 25));
          expect(result['is_error'], isFalse, reason: '${result['result']}');
          expect(jsonEncode(messages), contains('test/'));
          transport.close();
        }
        for (final agent in ['codex', 'antigravity']) {
          final proxy = await RemoteCommandProxy.find(client, agent);
          expect(proxy, isNotNull);
          final cancel = Completer<void>();
          expect(
            await proxy!.rewrite('git status', _remoteProj, cancel.future),
            'rtk git status',
          );
          expect(
            await proxy.rewrite('rtk git status', _remoteProj, cancel.future),
            'rtk git status',
          );
          expect(
            await proxy.rewrite('echo untouched', _remoteProj, cancel.future),
            'echo untouched',
          );
          expect(
            await proxy.rewrite(
              'git status && git diff',
              _remoteProj,
              cancel.future,
            ),
            'git status && git diff',
          );
        }
        // Use the harness's installed plugin, which sends tools over the
        // same bridge as Codex and Antigravity.
        final raw = entry.tool!;
        ToolPlugins.remoteTools[entry.id] = ToolSpec.parse({
          ...raw,
          'agents': {_pluginAId: (raw['agents'] as Map)['codex']},
        })!;
        final session = await startRemoteSession();
        addTearDown(session.close);
        final result = await session.callTool('Bash', {'command': 'ls /home'});
        expect(result['isError'], isNot(isTrue));
        expect(_resultText(result), contains('test/'));
        final fail = await session.callTool('Bash', {
          'command': 'echo failed; exit 7',
        });
        expect(fail['isError'], isTrue);
        expect(_resultText(fail), contains('failed'));
        await session.setPermissionMode('dontAsk');
        final denied = await session.callTool('Bash', {
          'command': 'echo nope > disallowed.txt',
        });
        expect(denied['isError'], isTrue);
        expect(
          (await dockerExec('test ! -e $_remoteProj/disallowed.txt')).exitCode,
          0,
        );
        ToolPlugins.remoteTools.clear();
        final plain = await startRemoteSession();
        addTearDown(plain.close);
        final unchanged = await plain.callTool('Bash', {'command': 'ls /home'});
        expect(_resultText(unchanged).trim(), 'test');
      },
      timeout: _e2eTimeout,
    );
  }

  test('5. Bash: stdout/stderr, non-zero exit, persistent cwd, explicit cwd override, >30k middle truncation, timeout + killTree, \$/cancel', () async {
    final session = await startRemoteSession();
    addTearDown(session.close);

    // stdout/stderr + non-zero exit code.
    final outErr = await session.callTool('Bash', {
      'command': 'echo OUT_LINE; echo ERR_LINE >&2; exit 7',
    });
    expect(outErr['isError'], isTrue);
    final outErrText = _resultText(outErr);
    expect(outErrText, contains('OUT_LINE'));
    expect(outErrText, contains('ERR_LINE'));
    expect(outErrText, contains('7'));

    // Persistent cwd across two calls.
    final cdRes = await session.callTool('Bash', {
      'command': 'mkdir -p sub && cd sub',
    });
    expect(cdRes['isError'], isNot(isTrue));
    final pwd1 = await session.callTool('Bash', {'command': 'pwd'});
    expect(_resultText(pwd1).trim(), contains('$_remoteProj/sub'));

    // Explicit cwd override does NOT mutate persistent cwd.
    final pwdTmp = await session.callTool('Bash', {
      'command': 'pwd',
      'cwd': '/tmp',
    });
    expect(_resultText(pwdTmp).trim(), contains('/tmp'));
    final pwd2 = await session.callTool('Bash', {'command': 'pwd'});
    expect(_resultText(pwd2).trim(), contains('$_remoteProj/sub'));

    // Large output > 30,000 chars is middle-truncated.
    final bigOut = await session.callTool('Bash', {
      'command':
          'python3 -c \'print("HEAD_MARKER_" + "X"*45000 + "_TAIL_MARKER")\'',
    });
    expect(bigOut['isError'], isNot(isTrue));
    final bigText = _resultText(bigOut);
    expect(bigText, contains('HEAD_MARKER_'));
    expect(bigText, contains('_TAIL_MARKER'));
    expect(bigText.length, lessThan(36000));

    // Timeout + killTree killing a spawned child `sleep 60` process.
    final timed = await session.callTool('Bash', {
      'command': 'sleep 60 & echo \$! > /tmp/e2e_child.pid; wait',
      'timeout': 600,
    });
    expect(timed['isError'], isTrue);
    final childPidOut = await dockerExec('cat /tmp/e2e_child.pid');
    final childPid = int.parse('${childPidOut.stdout}'.trim());
    var childDead = false;
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline)) {
      final probe = await dockerExec('kill -0 $childPid', check: false);
      if (probe.exitCode != 0) {
        childDead = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      childDead,
      isTrue,
      reason: 'Child sleep PID $childPid survived timeout killTree',
    );

    // $/cancel aborting a running command cleanly (triggered via transport interrupt -> cancelActive -> $/cancel).
    final sw = Stopwatch()..start();
    final pendingCancel = session.callTool('Bash', {
      'command': 'sleep 60 & echo \$! > /tmp/e2e_cancel.pid; wait',
      'timeout': 30000,
    }, id: 9901);
    var cancelPidStr = '';
    final pidDeadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(pidDeadline)) {
      final probe = await dockerExec(
        'test -s /tmp/e2e_cancel.pid && cat /tmp/e2e_cancel.pid',
        check: false,
      );
      if (probe.exitCode == 0 && '${probe.stdout}'.trim().isNotEmpty) {
        cancelPidStr = '${probe.stdout}'.trim();
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      cancelPidStr,
      isNotEmpty,
      reason: 'Cancel test child PID never appeared',
    );
    final cancelPid = int.parse(cancelPidStr);
    await session.interrupt();
    final cancelRes = await pendingCancel.timeout(const Duration(seconds: 15));
    sw.stop();
    expect(sw.elapsed.inSeconds, lessThan(15));
    expect(cancelRes['isError'], isTrue);

    var cancelChildDead = false;
    final cancelDeadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(cancelDeadline)) {
      final probe = await dockerExec('kill -0 $cancelPid', check: false);
      if (probe.exitCode != 0) {
        cancelChildDead = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      cancelChildDead,
      isTrue,
      reason: 'Child sleep PID $cancelPid survived \$/cancel killTree',
    );
  }, timeout: _e2eTimeout);

  test('5b. Bash(run_in_background: true) + TaskStop: non-mutating cwd, survives interrupt, output_file Read, PortForwards notice, dontAsk TaskStop, shell_id alias, closeSession cleanup', () async {
    final session = await startRemoteSession(
      permissionMode: 'bypassPermissions',
    );
    addTearDown(session.close);

    // Establish a persistent cwd first so we can verify background runs do not mutate it.
    expect(
      (await session.callTool('Bash', {
        'command': 'mkdir -p bgcwd && cd bgcwd',
      }))['isError'],
      isNot(isTrue),
    );
    expect(
      _resultText(await session.callTool('Bash', {'command': 'pwd'})).trim(),
      contains('$_remoteProj/bgcwd'),
    );

    final sw = Stopwatch()..start();
    final bgStart = await session.callTool('Bash', {
      'command':
          'cd /tmp; sleep 60 & echo \$! > /tmp/e2e_bg.pid; '
          'echo "BG_MARKER_READY"; '
          'echo "listening on http://127.0.0.1:45678"; '
          'wait',
      'run_in_background': true,
    });
    sw.stop();
    expect(bgStart['isError'], isNot(isTrue), reason: '$bgStart');
    expect(sw.elapsed.inSeconds, lessThan(10));

    final startText = _resultText(bgStart);
    final taskIdMatch = RegExp(r'task_id:\s*([^,\)\s]+)').firstMatch(startText);
    final outFileMatch = RegExp(r'Output is being written to:\s*(\S+?)\.\s')
        .firstMatch(startText);
    expect(taskIdMatch, isNotNull, reason: 'Missing task_id in: $startText');
    expect(
      outFileMatch,
      isNotNull,
      reason: 'Missing output_file in: $startText',
    );
    final taskId = taskIdMatch!.group(1)!;
    final outputFile = outFileMatch!.group(1)!;

    // Persistent cwd is unchanged despite `cd /tmp` inside the background task.
    expect(
      _resultText(await session.callTool('Bash', {'command': 'pwd'})).trim(),
      contains('$_remoteProj/bgcwd'),
    );

    final bgPid = await waitForPidFile('/tmp/e2e_bg.pid');

    // Foreground turn interrupt must NOT kill the detached background task.
    await session.interrupt();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final stillAlive = await dockerExec('kill -0 $bgPid', check: false);
    expect(
      stillAlive.exitCode,
      0,
      reason: 'Background PID $bgPid died on foreground interrupt',
    );

    // Background stdout/stderr reaches PortForwards.notice via tool/taskUpdate.
    await until(
      () => portForwards.notices.any(
        (n) => n.host == _hostAlias && n.text.contains('45678'),
      ),
      timeout: const Duration(seconds: 10),
    );

    // Read `output_file` via remote `Read` MCP tool and verify marker.
    var logContent = '';
    final logDeadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(logDeadline)) {
      final readLog = await session.callTool('Read', {'file_path': outputFile});
      if (readLog['isError'] != true) {
        logContent = _resultText(readLog);
        if (logContent.contains('BG_MARKER_READY')) break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    expect(logContent, contains('BG_MARKER_READY'));
    expect(logContent, contains('127.0.0.1:45678'));

    // TaskStop is auto-allowed with 0 approval prompts even in `dontAsk` mode.
    await session.setPermissionMode('dontAsk');
    session.permissionRequests.clear();
    final stopped = await session.callTool('TaskStop', {'task_id': taskId});
    expect(stopped['isError'], isNot(isTrue), reason: '$stopped');
    expect(session.permissionRequests, isEmpty);
    await expectPidDead(bgPid, context: 'TaskStop(task_id)');

    // Stopping the same task again returns a `not running` error.
    final stopAgain = await session.callTool('TaskStop', {'task_id': taskId});
    expect(stopAgain['isError'], isTrue);
    expect(_resultText(stopAgain).toLowerCase(), contains('not running'));

    // `shell_id` alias works on a second background task.
    await session.setPermissionMode('bypassPermissions');
    final bg2 = await session.callTool('Bash', {
      'command': 'sleep 60 & echo \$! > /tmp/e2e_bg2.pid; wait',
      'run_in_background': true,
    });
    expect(bg2['isError'], isNot(isTrue));
    final taskId2 = RegExp(r'task_id:\s*([^,\)\s]+)')
        .firstMatch(_resultText(bg2))!
        .group(1)!;
    final bgPid2 = await waitForPidFile('/tmp/e2e_bg2.pid');
    final stopped2 = await session.callTool('TaskStop', {'shell_id': taskId2});
    expect(stopped2['isError'], isNot(isTrue), reason: '$stopped2');
    await expectPidDead(bgPid2, context: 'TaskStop(shell_id)');

    // Closing the session kills any still-running background task via tool/closeSession.
    final bg3 = await session.callTool('Bash', {
      'command': 'sleep 60 & echo \$! > /tmp/e2e_bg3.pid; wait',
      'run_in_background': true,
    });
    expect(bg3['isError'], isNot(isTrue));
    final bgPid3 = await waitForPidFile('/tmp/e2e_bg3.pid');
    await session.close();
    await expectPidDead(bgPid3, context: 'session close / tool/closeSession');
  }, timeout: _e2eTimeout);

  test('6. Permission modes, Bash read-only auto-allow, dangerous alwaysAllow, & zero double-prompts', () async {
    await writeRemoteText('$_remoteProj/perm.txt', 'v1\n');
    final session = await startRemoteSession(permissionMode: 'plan');
    addTearDown(session.close);

    // Track `can_use_tool` prompts without setting `allowAlways`.
    var allowNext = true;
    session.onCanUseTool = (toolName, input) => allowNext
        ? {'behavior': 'allow', 'updatedInput': input}
        : {'behavior': 'deny', 'message': 'Denied by E2E test'};

    // Read & safe in-workspace read-only Bash are auto-allowed in `plan`.
    expect(
      (await session.callTool('Read', {'file_path': 'perm.txt'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'ls'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'pwd'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {
        'command': 'grep v1 perm.txt',
      }))['isError'],
      isNot(isTrue),
    );
    expect(session.permissionRequests, isEmpty);

    // `plan` blocks Edit and Write without prompting.
    final planEdit = await session.callTool('Edit', {
      'file_path': 'perm.txt',
      'old_string': 'v1',
      'new_string': 'v2',
    });
    expect(planEdit['isError'], isTrue);
    expect(_resultText(planEdit).toLowerCase(), contains('plan'));
    final planWrite = await session.callTool('Write', {
      'file_path': 'perm-new.txt',
      'content': 'nope\n',
    });
    expect(planWrite['isError'], isTrue);
    expect(_resultText(planWrite).toLowerCase(), contains('plan'));
    expect(session.permissionRequests, isEmpty);

    // `acceptEdits`: Read, Edit, Write, read-only Bash, and safe in-workspace
    // filesystem programs (mkdir/cp) auto-allow; redirecting Bash still prompts.
    await session.setPermissionMode('acceptEdits');
    expect(
      (await session.callTool('Read', {'file_path': 'perm.txt'}))['isError'],
      isNot(isTrue),
    );
    final aeEdit = await session.callTool('Edit', {
      'file_path': 'perm.txt',
      'old_string': 'v1',
      'new_string': 'v2',
    });
    expect(aeEdit['isError'], isNot(isTrue));
    expect(
      (await session.callTool('Write', {
        'file_path': 'perm-ae.txt',
        'content': 'ok\n',
      }))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'ls'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'mkdir fsdir'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {
        'command': 'cp perm.txt fsdir/copy.txt',
      }))['isError'],
      isNot(isTrue),
    );
    expect(session.permissionRequests, isEmpty);

    final aeBash = await session.callTool('Bash', {
      'command': 'echo x > out.txt',
    });
    expect(aeBash['isError'], isNot(isTrue));
    expect(session.permissionRequests.map((r) => r.toolName), ['Bash']);

    // Verify denial propagates as isError.
    allowNext = false;
    final deniedBash = await session.callTool('Bash', {
      'command': 'echo nope > out2.txt',
    });
    expect(deniedBash['isError'], isTrue);
    allowNext = true;

    // `default`: Read and safe in-workspace read-only Bash auto-allow;
    // redirects, outside-workspace reads, command substitutions, Edit, Write prompt.
    session.permissionRequests.clear();
    await session.setPermissionMode('default');
    expect(
      (await session.callTool('Read', {'file_path': 'perm.txt'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'ls'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {'command': 'pwd'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {
        'command': 'grep v2 perm.txt',
      }))['isError'],
      isNot(isTrue),
    );
    expect(session.permissionRequests, isEmpty);

    await session.callTool('Bash', {'command': 'echo def > def.txt'});
    await session.callTool('Bash', {'command': 'cat /etc/hostname'});
    await session.callTool('Bash', {'command': r'echo $(id)'});
    await session.callTool('Edit', {
      'file_path': 'perm.txt',
      'old_string': 'v2',
      'new_string': 'v3',
    });
    await session.callTool('Write', {
      'file_path': 'perm-def.txt',
      'content': 'def\n',
    });
    expect(session.permissionRequests.map((r) => r.toolName), [
      'Bash',
      'Bash',
      'Bash',
      'Edit',
      'Write',
    ]);
    final normalBashReq = session.permissionRequests.first;
    expect(normalBashReq.permissionSuggestions, isNotEmpty);

    // Dangerous command (`sudo id`, denied so it never executes) still prompts
    // with empty `permission_suggestions` (alwaysAllowLabel == null in ClaudeCodeKernel).
    session.permissionRequests.clear();
    allowNext = false;
    final sudoRes = await session.callTool('Bash', {'command': 'sudo id'});
    allowNext = true;
    expect(sudoRes['isError'], isTrue);
    expect(session.permissionRequests.map((r) => r.toolName), ['Bash']);
    final sudoReq = session.permissionRequests.single;
    expect(sudoReq.permissionSuggestions, isEmpty);

    final inject = _InjectControlTransport();
    final permKernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      const KernelContext(
        cwd: _remoteProjUri,
        settings: {'permission': 'default'},
      ),
      start: (_) async => inject,
      providers: ModelProviders.memory(providers: const []),
    );
    addTearDown(permKernel.dispose);
    final approvals = <ApprovalRequest>[];
    final kSub = permKernel.events.listen((ev) {
      if (ev is InteractionRequested && ev.request is ApprovalRequest) {
        approvals.add(ev.request as ApprovalRequest);
      }
    });
    addTearDown(kSub.cancel);
    permKernel.prepare();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    inject.inject({
      'type': 'control_request',
      'request_id': 'e2e-sudo-1',
      'request': sudoReq.rawRequest,
    });
    await until(() => approvals.isNotEmpty);
    expect(approvals.single.alwaysAllowLabel, isNull);

    // Zero double-prompts: outer fake plugin asks approval for mcp__remote__Bash
    // → transport auto-approves without emitting can_use_tool; then the actual
    // MCP Bash call emits exactly ONE can_use_tool (`Bash`).
    session.permissionRequests.clear();
    final beforeAnswers = session.channel.answers.length;
    final sendParams = await session.sendUserAndWaitTurn('Run echo via remote');
    final turnId = (sendParams['turn']! as Map)['id']! as String;
    session.channel.emitEvent(session.instanceId, {
      'type': 'turnStarted',
      'turnId': turnId,
    });
    session.channel.emitEvent(session.instanceId, {
      'type': 'interactionRequested',
      'request': {
        'id': 'outer-perm-1',
        'type': 'approval',
        'title': 'Run remote Bash',
        'toolName': 'mcp__remote__Bash',
      },
    });
    await until(() => session.channel.answers.length > beforeAnswers);
    final outerAnswer = session.channel.answers.last;
    expect(outerAnswer['requestId'], 'outer-perm-1');
    expect(
      (outerAnswer['answer']! as Map)['decision'],
      anyOf('allowOnce', 'allowAlways'),
    );
    expect(session.permissionRequests, isEmpty);

    final innerBash = await session.callTool('Bash', {
      'command': 'echo once > once.txt',
    });
    expect(innerBash['isError'], isNot(isTrue));
    expect(session.permissionRequests.map((r) => r.toolName), ['Bash']);
    await session.finishTurn(turnId, assistantText: 'Ran.');

    // `bypassPermissions`: auto-allows Read, Bash, Edit, and Write (0 prompts).
    session.permissionRequests.clear();
    await session.setPermissionMode('bypassPermissions');
    expect(
      (await session.callTool('Read', {'file_path': 'perm.txt'}))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Bash', {
        'command': 'echo bp > bp.txt',
      }))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Edit', {
        'file_path': 'perm.txt',
        'old_string': 'v3',
        'new_string': 'v4',
      }))['isError'],
      isNot(isTrue),
    );
    expect(
      (await session.callTool('Write', {
        'file_path': 'perm-bp.txt',
        'content': 'bp\n',
      }))['isError'],
      isNot(isTrue),
    );
    expect(session.permissionRequests, isEmpty);

    // Also verify `ClaudeCodeKernel` passes real `bypassPermissions` (not downgraded
    // to `acceptEdits`) when launching a remote plugin.
    manager.recordPluginModels(_pluginAId, [
      const KernelOption('m1', 'M1', Icons.hub_outlined, ''),
    ]);
    ClaudeLaunch? capturedLaunch;
    final kernel = ClaudeCodeKernel(
      MockKernels.claudeCode,
      KernelContext(
        cwd: _remoteProjUri,
        settings: const {'permission': 'bypassPermissions'},
      ),
      start: (launch) async {
        capturedLaunch = launch;
        return MockClaudeCodeTransport();
      },
      providers: ModelProviders.memory(providers: const []),
    );
    addTearDown(kernel.dispose);
    final pluginOption = kernel.model.options.firstWhere(
      (o) => o.group?.id == 'plugin:$_pluginAId' || o.id.contains(_pluginAId),
    );
    kernel.model.select(pluginOption.id);
    kernel.prepare();
    await until(() => capturedLaunch != null);
    expect(capturedLaunch!.permissionMode, 'bypassPermissions');
    expect(capturedLaunch!.pluginId, _pluginAId);
  }, timeout: _e2eTimeout);

  test('7. Remote ForeignBrief + remote user MCP server over forwarded loopback HTTP', () async {
    await writeRemoteText('$_remoteProj/CLAUDE.md', 'REMOTE_CLAUDE_SENTINEL\n');
    await writeRemoteText(
      '$_remoteProj/.claude/rules/r.md',
      'REMOTE_RULE_SENTINEL\n',
    );
    await writeRemoteText(
      '$_remoteProj/.claude/skills/demo/SKILL.md',
      '---\ndescription: Demo remote skill\n---\nDEMO_SKILL_SECRET_BODY\n',
    );
    await writeRemoteText('$_remoteProj/fake_mcp.py', _fakeStdioMcpPy);
    await writeRemoteText(
      '$_remoteProj/.mcp.json',
      jsonEncode({
        'mcpServers': {
          'docker-echo': {
            'command': 'python3',
            'args': ['$_remoteProj/fake_mcp.py'],
          },
        },
      }),
    );

    final session = await startRemoteSession();
    addTearDown(session.close);

    // Inspect ForeignBrief delivered to local plugin.
    final briefJson = jsonEncode(session.createParams['brief']);
    expect(briefJson, contains('REMOTE_CLAUDE_SENTINEL'));
    expect(briefJson, contains('REMOTE_RULE_SENTINEL'));
    expect(briefJson, contains('$_remoteProj/.claude/skills/demo/SKILL.md'));
    expect(briefJson, isNot(contains('DESKTOP_DECOY_CLAUDE_MD')));

    // Local plugin reads SKILL.md via remote Read.
    final skillRead = await session.callTool('Read', {
      'file_path': '$_remoteProj/.claude/skills/demo/SKILL.md',
    });
    expect(skillRead['isError'], isNot(isTrue));
    expect(_resultText(skillRead), contains('DEMO_SKILL_SECRET_BODY'));

    // Remote user MCP server is forwarded over local loopback HTTP; desktop decoy excluded.
    final servers = session.mcpServersByName;
    expect(
      servers.containsKey('docker-echo'),
      isTrue,
      reason: 'Servers: ${servers.keys}',
    );
    expect(servers.containsKey('desktop-decoy'), isFalse);
    final echoUrl = Uri.parse(servers['docker-echo']!['url']! as String);
    expect(echoUrl.scheme, 'http');
    expect(echoUrl.host, '127.0.0.1');

    // Initialize and call remote_echo on the forwarded loopback URL.
    await session.callMcp('docker-echo', 'initialize', {
      'protocolVersion': '2024-11-05',
      'capabilities': const <String, Object?>{},
      'clientInfo': const {'name': 'e2e', 'version': '1.0.0'},
    });
    await session.notifyMcp('docker-echo', 'notifications/initialized');
    final echoTools = await session.callMcp('docker-echo', 'tools/list');
    final echoToolNames = [
      for (final t in ((echoTools['result']! as Map)['tools']! as List))
        (t! as Map)['name']! as String,
    ];
    expect(echoToolNames, contains('remote_echo'));

    final echoCall = await session.callTool('remote_echo', {
      'msg': 'hello-ssh',
    }, serverName: 'docker-echo');
    expect(echoCall['isError'], isNot(isTrue));
    expect(_resultText(echoCall), contains('ECHO:hello-ssh:FROM_DOCKER'));
  }, timeout: _e2eTimeout);

  test('8. Remote SessionStore persistence & cross-plugin handoff', () async {
    final sessionA = await startRemoteSession(
      pluginId: _pluginAId,
      bootstrap: false,
    );
    final sendA = await sessionA.sendUserAndWaitTurn(
      'Remember secret alpha-42',
    );
    final turnAId = (sendA['turn']! as Map)['id']! as String;
    sessionA.channel.emitEvent(sessionA.instanceId, {
      'type': 'turnStarted',
      'turnId': turnAId,
    });
    await sessionA.finishTurn(turnAId, assistantText: 'Noted: alpha-42.');
    final persistedId =
        sessionA.sessionId ?? sessionA.createParams['sessionId'] as String?;
    expect(persistedId, isNotNull);
    await sessionA.close();

    // Verify remote JSONL via claude/readRaw AND directly inside Docker.
    final client = hosts[_hostAlias].client ?? await hosts[_hostAlias].ready;
    final raw = await client.claudeReadRaw(_remoteProj, persistedId!);
    expect(raw, isNotNull, reason: 'Expected remote JSONL for $persistedId');
    expect(raw!.text, contains('alpha-42'));
    expect(raw.text, contains('Noted: alpha-42.'));

    final cat = await dockerExec('cat "${raw.file.replaceAll('"', '\\"')}"');
    expect('${cat.stdout}', contains('alpha-42'));
    expect('${cat.stdout}', contains('Noted: alpha-42.'));

    // Reopen with local plugin B and verify handoff includes the prior turn.
    final sessionB = await startRemoteSession(
      pluginId: _pluginBId,
      resume: persistedId,
      bootstrap: false,
    );
    addTearDown(sessionB.close);

    final sendB = await sessionB.sendUserAndWaitTurn('What was the secret?');
    final handoffBlob = jsonEncode({
      'create': sessionB.createParams,
      'send': sendB,
    });
    expect(handoffBlob, contains('alpha-42'));
    expect(handoffBlob, contains('Noted: alpha-42.'));
  }, timeout: _e2eTimeout);

  test('9. Local isolation & non-leakage (scratch dir, tools:[], baocode SDK, local & non-plugin launches)', () async {
    final remoteSession = await startRemoteSession(
      directories: const ['ssh://$_hostAlias$_remoteHome/extra'],
    );
    addTearDown(remoteSession.close);

    final cp = remoteSession.createParams;
    final pluginCwd = cp['cwd']! as String;
    expect(pluginCwd, isNot(startsWith('ssh://')));
    expect(pluginCwd, isNot(_remoteProj));
    expect(pluginCwd, isNot(desktopHome.path));
    expect(pluginCwd, isNot(repoRoot));
    expect(Directory(pluginCwd).existsSync(), isTrue);
    expect(Directory(pluginCwd).listSync(), isEmpty);
    expect(cp.containsKey('handoffDir'), isFalse);

    final workspace = (cp['workspace']! as Map).cast<String, Object?>();
    expect(workspace['tools'], isEmpty);
    expect(workspace['folders'] ?? const <Object?>[], isEmpty);
    expect(workspace['reaches'] ?? const <Object?>[], isEmpty);
    final brief = (cp['brief'] as Map?)?.cast<String, Object?>();
    if (brief != null && brief.containsKey('directories')) {
      expect(brief['directories'], isEmpty);
    }

    // `baocode` SDK server is reachable; `remote` is not in sdkServers or mcp_status.
    final sdkServers = (cp['sdkServers'] as List?) ?? const [];
    expect(sdkServers, isNot(contains(RemoteMcpServer.serverName)));
    final servers = remoteSession.mcpServersByName;
    expect(servers.containsKey('baocode'), isTrue);
    expect(servers.containsKey(RemoteMcpServer.serverName), isTrue);

    final sdkResp = await remoteSession.callMcp('baocode', 'tools/list');
    expect(remoteSession.sdkServerCalls, contains('baocode'));
    expect(jsonEncode(sdkResp), contains('sdk_ping'));

    final mcpStatus = await remoteSession.control('mcp_status');
    final statusNames = [
      for (final s in ((mcpStatus['mcpServers'] as List?) ?? const []))
        (s! as Map)['name'],
    ];
    expect(statusNames, isNot(contains(RemoteMcpServer.serverName)));

    // Local project plugin launch must NOT expose `remote` MCP.
    final localProj = Directory(p.join(localTmp.path, 'local-proj'))
      ..createSync(recursive: true);
    final localSession = await startRemoteSession(cwd: localProj.path);
    addTearDown(localSession.close);
    expect(
      localSession.mcpServersByName.containsKey(RemoteMcpServer.serverName),
      isFalse,
    );

    // Non-plugin remote launch (builtin/CC) stays on RemoteClaudeTransport, not local plugin.
    final startsBefore = totalLocalChannelStarts;
    final nonPluginTransport = await startClaude(
      ClaudeLaunch(
        cwd: _remoteProjUri,
        pluginId: null,
        builtinCore: true,
        env: const {'ANTHROPIC_API_KEY': 'sk-ant-e2e-dummy'},
      ),
    );
    addTearDown(() async {
      nonPluginTransport.close();
      await nonPluginTransport.exited.timeout(const Duration(seconds: 10));
    });
    expect(nonPluginTransport, isA<RemoteClaudeTransport>());
    expect(nonPluginTransport, isNot(isA<PluginClaudeTransport>()));
    expect(totalLocalChannelStarts, startsBefore);
  }, timeout: _e2eTimeout);
}
