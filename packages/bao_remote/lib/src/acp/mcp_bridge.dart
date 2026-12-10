import 'dart:async';
import 'dart:convert';

import 'package:bao_agent/bao_agent.dart';
import 'package:path/path.dart' as p;

import 'mcp_endpoint.dart';
import 'mcp_http_server.dart';

typedef ControlRequester = Future<Map<String, Object?>> Function(
  String subtype,
  Map<String, Object?> fields,
);

/// Bridges both app SDK MCP servers and connected external MCP servers from
/// [McpManager] to `agy acp` over a single shared loopback [McpHttpServer].
class AgyMcpBridge implements McpHost {
  AgyMcpBridge({
    required String cwd,
    required this.directories,
    required this.baseEnvironment,
    required Map<String, Object?> flagSettings,
    required this.strictMcpConfig,
    required List<String> sdkServers,
    required this.hostRequest,
    required this.onSdkMessage,
    this.onExternalToolResult,
    this.onChanged,
  }) : cwd = p.normalize(cwd),
       _sdkServers = [...sdkServers] {
    paths = AgentPaths.from(baseEnvironment);
    settings = AgentSettings(paths: paths, cwd: this.cwd, flag: flagSettings);
    plugins = loadPlugins(paths, settings);
    manager = McpManager(this)..onToolsChanged = () => onChanged?.call();
    _syncDenyRules();
  }

  @override
  final String cwd;
  final List<String> directories;
  final Map<String, String> baseEnvironment;
  @override
  final bool strictMcpConfig;
  @override
  final ControlRequester hostRequest;
  final Future<Map<String, Object?>?> Function(
    String server,
    Map<String, Object?> message,
  )
  onSdkMessage;
  final void Function(
    String server,
    Map<String, Object?> message,
    Map<String, Object?>? answer,
  )?
  onExternalToolResult;
  final void Function()? onChanged;

  @override
  late final AgentPaths paths;
  @override
  late final AgentSettings settings;
  @override
  late List<Plugin> plugins;
  late final McpManager manager;

  @override
  List<String> get sdkServers => const [];
  @override
  HookRunner? get hooks => null;
  @override
  List<String> get workingDirectories => [cwd, ...directories];

  Map<String, String>? _environment;
  Map<String, String>? _commandEnvironment;

  @override
  Map<String, String> get environment => _environment ??= caseFoldedEnvironment(
    {...baseEnvironment, ...settings.env},
  );

  @override
  Map<String, String> get commandEnvironment =>
      _commandEnvironment ??= caseFoldedEnvironment({
        ...baseEnvironment,
        ...settings.env,
        'CLAUDECODE': '1',
        'CLAUDE_CODE_ENTRYPOINT': 'baocode-acp',
        'GIT_EDITOR': 'true',
      });

  List<String> _sdkServers;
  Future<void>? _ready;
  McpHttpServer? _httpServer;
  final Map<String, McpEndpoint> _endpoints = {};
  final Map<String, String> _keys = {};
  int _nextKey = 0;
  final Set<String> _deniedServers = {};
  final Map<String, Set<String>> _deniedTools = {};
  String? _exposedSignature;

  List<String> get allServerNames => [..._sdkServers, ...manager.servers.keys];
  bool get needsRefresh =>
      _exposedSignature != null && _signature() != _exposedSignature;

  void setSdkServers(List<String> servers) => _sdkServers = [...servers];
  void start() => _ready ??= manager.start().catchError((Object _) {});
  Future<void> ensureStarted() {
    start();
    return _ready!;
  }

  void applyFlagSettings(Map<String, Object?> flagSettings) {
    settings.applyFlag(flagSettings);
    _environment = null;
    _commandEnvironment = null;
    _syncDenyRules();
  }

  static ({String server, String? tool})? _parseMcpRule(Object? raw) {
    if (raw is! String || !raw.startsWith('mcp__')) return null;
    final rest = raw.substring(5);
    final sep = rest.indexOf('__');
    if (sep < 0) return rest.isEmpty ? null : (server: rest, tool: null);
    final server = rest.substring(0, sep);
    final tool = rest.substring(sep + 2);
    return server.isEmpty || tool.isEmpty ? null : (server: server, tool: tool);
  }

  void _syncDenyRules() {
    _deniedServers.clear();
    _deniedTools.clear();
    final permissions = settings.layer(SettingsSource.flag)['permissions'];
    if (permissions is! Map || permissions['deny'] is! List) return;
    for (final raw in permissions['deny'] as List) {
      switch (_parseMcpRule(raw)) {
        case (:final server, tool: null):
          _deniedServers.add(server);
        case (:final server, tool: final tool?):
          _deniedTools.putIfAbsent(server, () => {}).add(tool);
        case null:
      }
    }
  }

  bool isServerDenied(String serverName) =>
      _deniedServers.contains(mcpNormalize(serverName));

  bool isToolDenied(String serverName, String toolName) {
    final norm = mcpNormalize(serverName);
    return _deniedServers.contains(norm) ||
        (_deniedTools[norm]?.contains(mcpNormalize(toolName)) ?? false);
  }

  bool isToolNameDenied(String? fullToolName) =>
      switch (_parseMcpRule(fullToolName)) {
        (:final server, :final tool) =>
          _deniedServers.contains(server) ||
              (tool != null && (_deniedTools[server]?.contains(tool) ?? false)),
        null => false,
      };

  List<McpServer> _exposedExternal() => [
    for (final s in manager.servers.values)
      if (s.connected &&
          !_sdkServers.contains(s.name) &&
          !isServerDenied(s.name))
        s,
  ];

  String _signature() => jsonEncode([
    _sdkServers,
    [
      for (final s in _exposedExternal())
        [
          s.name,
          [
            for (final t in s.tools)
              if (!isToolDenied(s.name, '${t['name'] ?? ''}')) t['name'],
          ],
        ],
    ],
  ]);

  /// Builds `mcpServers` entries for ACP `session/new` and `session/resume`.
  Future<List<Map<String, Object?>>> mcpServers() async {
    await ensureStarted();
    final external = _exposedExternal();
    if (_sdkServers.isEmpty && external.isEmpty) {
      _exposedSignature = _signature();
      return const [];
    }
    final httpServer = _httpServer ??= await McpHttpServer.open();
    final activeKeys = <String>{};
    final out = <Map<String, Object?>>[];
    void mount(String prefix, String name, McpHandler handler) {
      final key = _keys.putIfAbsent(
        '$prefix:$name',
        () => '$prefix-${++_nextKey}',
      );
      activeKeys.add(key);
      final endpoint = _endpoints[key] = httpServer.serve(key, handler);
      out.add({
        'type': 'http',
        'name': name,
        'url': '${endpoint.url}',
        'headers': [
          for (final e in endpoint.headers.entries)
            {'name': e.key, 'value': e.value},
        ],
      });
    }

    for (final name in _sdkServers) {
      mount('sdk', name, (msg) => onSdkMessage(name, msg));
    }
    for (final s in external) {
      mount('ext', s.name, (msg) => _handleExternal(s, msg));
    }
    for (final k
        in _endpoints.keys.where((k) => !activeKeys.contains(k)).toList()) {
      unawaited(_endpoints.remove(k)?.close());
    }
    _exposedSignature = _signature();
    return out;
  }

  Future<Map<String, Object?>?> _handleExternal(
    McpServer server,
    Map<String, Object?> message,
  ) async {
    if (!message.containsKey('id')) return null;
    final id = message['id'];
    final method = message['method'] as String? ?? '';
    final params =
        (message['params'] as Map?)?.cast<String, Object?>() ?? const {};
    Map<String, Object?> ok(Object? result) => {
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    };
    Map<String, Object?> err(int code, String msg) => {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': msg},
    };
    try {
      switch (method) {
        case 'initialize':
          final caps = server.capabilities;
          return ok({
            'protocolVersion': params['protocolVersion'] ?? mcpProtocolVersion,
            'capabilities': {
              if (caps.containsKey('tools') ||
                  caps.isEmpty ||
                  server.tools.isNotEmpty)
                'tools': const {'listChanged': false},
              if (caps.containsKey('resources') || server.resources.isNotEmpty)
                'resources': const {'listChanged': false},
              if (caps.containsKey('prompts') || server.prompts.isNotEmpty)
                'prompts': const {'listChanged': false},
            },
            'serverInfo': server.serverInfo.isNotEmpty
                ? server.serverInfo
                : {'name': server.name, 'version': '1.0.0'},
            if (server.instructions case final String text when text.isNotEmpty)
              'instructions': text,
          });
        case 'ping':
          return ok(const <String, Object?>{});
        case 'tools/list':
          return ok({
            'tools': [
              for (final t in server.tools)
                if (!isToolDenied(server.name, '${t['name'] ?? ''}')) t,
            ],
          });
        case 'tools/call':
          final toolName = '${params['name'] ?? ''}';
          if (isToolDenied(server.name, toolName)) {
            return ok({
              'content': [
                {
                  'type': 'text',
                  'text':
                      'MCP tool "$toolName" on "${server.name}" is disabled.',
                },
              ],
              'isError': true,
            });
          }
          final args =
              (params['arguments'] as Map?)?.cast<String, Object?>() ??
              const <String, Object?>{};
          final result = await manager.callTool(server, toolName, args);
          onExternalToolResult?.call(server.name, message, {'result': result});
          return ok(result);
        case 'resources/list':
          return ok({'resources': server.resources});
        case 'resources/templates/list':
          return ok(const {'resourceTemplates': <Object?>[]});
        case 'resources/read':
          return ok(
            await manager.readResource(server, '${params['uri'] ?? ''}'),
          );
        case 'prompts/list':
          return ok({'prompts': server.prompts});
        case 'prompts/get':
          final rawArgs = params['arguments'] as Map? ?? const {};
          return ok(
            await manager.getPrompt(server, '${params['name'] ?? ''}', {
              for (final e in rawArgs.entries) '${e.key}': '${e.value ?? ''}',
            }),
          );
        default:
          return err(-32601, 'Method not found: $method');
      }
    } on JsonRpcError catch (error) {
      return err(error.code ?? -32603, error.message);
    } on Object catch (error) {
      return err(-32603, '$error');
    }
  }

  Map<String, Object?> statusSnapshot() => {
    'mcpServers': [
      for (final name in _sdkServers)
        {'name': name, 'status': 'connected', 'scope': 'sdk'},
      for (final s
          in (manager.status()['mcpServers'] as List<Object?>? ?? const []))
        if (s is! Map || !_sdkServers.contains(s['name'])) s,
    ],
  };

  Future<Map<String, Object?>> mcpStatus() async {
    await ensureStarted();
    return statusSnapshot();
  }

  Future<void> reload() async {
    await ensureStarted();
    settings.reload();
    plugins = loadPlugins(paths, settings);
    _environment = null;
    _commandEnvironment = null;
    await manager.connectNew();
  }

  Future<void> close() async {
    for (final endpoint in _endpoints.values) {
      unawaited(endpoint.close());
    }
    _endpoints.clear();
    await Future.wait([
      manager.close().catchError((Object _) {}),
      if (_httpServer != null) _httpServer!.close().catchError((Object _) {}),
    ]);
    _httpServer = null;
  }
}
