import 'dart:async';

import 'package:path/path.dart' as p;

import '../config/extensions.dart';
import '../config/paths.dart';
import '../config/settings.dart';
import '../util/json.dart';
import '../util/processes.dart';
import 'jsonrpc.dart';
import 'mcp_manager.dart';
import 'oauth.dart';
import 'transports.dart';

/// Creates an [McpTransport] for [server] (overridable in tests).
typedef McpTransportFactory = McpTransport Function(
  McpServer server, {
  required Map<String, String> environment,
  required Map<String, String> commandEnvironment,
  required String cwd,
  McpOAuth? oauth,
});

/// Lazy, pure-Dart JSON-RPC bridge over configured stdio/HTTP/SSE MCP servers.
///
/// Designed to sit behind an HTTP loopback server (such as `McpHttpServer` in
/// `bao_remote`), shared between desktop plugin hosts and remote SSH/WSL hosts:
/// - Discovers user, project, local, flag, Claude plugin, and optional extra
///   MCP servers via [McpManager.discoverConfigured].
/// - Starts and initializes each upstream server lazily on its first JSON-RPC
///   request (with a connect timeout and non-fatal error reporting) so one
///   broken server never blocks session startup or other servers.
/// - Enforces project-level `disabledMcpServers` as well as dynamic
///   switch-level disabled servers, disabled tools, and `mcp__*` deny rules
///   (excluding disabled servers at discovery, rejecting mid-session calls,
///   disconnecting disabled upstreams, and filtering disabled tools out of
///   `tools/list` and rejecting them on `tools/call`).
/// - Strips headers, env values, bearer tokens, URL userinfo, and URL queries
///   from error messages and [statuses].
class McpBridge {
  McpBridge({
    required Map<String, McpServer> servers,
    required this.cwd,
    Map<String, String> environment = const {},
    Map<String, String>? commandEnvironment,
    List<String> roots = const [],
    String? oauthStoreFile,
    Set<String> projectDisabledServers = const {},
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String> deniedRules = const {},
    Duration? connectTimeout,
    Duration? toolTimeout,
    McpTransportFactory? transportFactory,
  }) : _environment = Map<String, String>.unmodifiable(environment),
       _commandEnvironment = Map<String, String>.unmodifiable(
         commandEnvironment ?? environment,
       ),
       _roots = List<String>.unmodifiable(roots.isEmpty ? [cwd] : roots),
       _oauth = oauthStoreFile == null
           ? null
           : McpOAuth(storeFile: oauthStoreFile, environment: environment),
       _projectDisabledServers = Set<String>.unmodifiable(
         projectDisabledServers,
       ),
       _disabledServers = Set<String>.of(disabledServers),
       _disabledTools = _copyToolSets(disabledTools),
       _deniedRules = Set<String>.of(deniedRules),
       _connectTimeout =
           connectTimeout ??
           _envTimeout(
             commandEnvironment ?? environment,
             'MCP_TIMEOUT',
             defaultConnectTimeoutMs,
           ),
       _toolTimeout =
           toolTimeout ??
           _envTimeout(
             commandEnvironment ?? environment,
             'MCP_TOOL_TIMEOUT',
             defaultToolTimeoutMs,
           ),
       _transportFactory = transportFactory ?? _defaultTransportFactory {
    for (final MapEntry(:key, :value) in servers.entries) {
      if (value.type == 'sdk') continue;
      final entry = _BridgedServer(value);
      if (isServerDisabled(key)) {
        value.status = 'disabled';
      } else {
        value.status = 'pending';
      }
      _servers[key] = entry;
    }
  }

  /// Discovers configured MCP servers for [cwd] and constructs an [McpBridge].
  ///
  /// When [strictMcpConfig] is true, only `flagSettings['mcpServers']` are
  /// included (user, project, local, Claude plugin, and [extraServers] are
  /// omitted). If [deniedRules] is null, `mcp__*` rules are parsed from
  /// `flagSettings['permissions']['deny']`.
  factory McpBridge.discover({
    required Map<String, String> environment,
    required String cwd,
    Map<String, Object?> flagSettings = const {},
    bool strictMcpConfig = false,
    Map<String, Map<String, Object?>> extraServers = const {},
    String extraScope = 'plugin',
    List<String> additionalRoots = const [],
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String>? deniedRules,
    Duration? connectTimeout,
    Duration? toolTimeout,
    McpTransportFactory? transportFactory,
  }) {
    final paths = AgentPaths.from(environment);
    final settings = AgentSettings(paths: paths, cwd: cwd, flag: flagSettings);
    final plugins = strictMcpConfig
        ? const <Plugin>[]
        : loadPlugins(paths, settings);
    final configured = McpManager.discoverConfigured(
      paths: paths,
      cwd: cwd,
      settings: settings,
      plugins: plugins,
      strictMcpConfig: strictMcpConfig,
      extraServers: extraServers,
      extraScope: extraScope,
    )..removeWhere((_, server) => server.type == 'sdk');
    final projectDisabled = McpManager.disabledServerNames(paths, cwd);
    final commandEnv = McpManager.commandEnvironmentFor(environment, settings);
    final expandEnv = caseFoldedEnvironment({
      ...environment,
      for (final MapEntry(:key, :value) in settings.env.entries)
        if ((key != 'ANTHROPIC_API_KEY' && key != 'ANTHROPIC_AUTH_TOKEN') ||
            environment[key] == value)
          key: value,
    });
    return McpBridge(
      servers: configured,
      cwd: cwd,
      environment: expandEnv,
      commandEnvironment: commandEnv,
      roots: [cwd, ...additionalRoots],
      oauthStoreFile: p.join(paths.configDir, '.baocode-mcp-oauth.json'),
      projectDisabledServers: projectDisabled,
      disabledServers: {
        ...disabledServersFromSettings(flagSettings),
        ...disabledServers,
      },
      disabledTools: _mergeToolSets(
        disabledToolsFromSettings(flagSettings),
        disabledTools,
      ),
      deniedRules: deniedRules ?? deniedRulesFromSettings(flagSettings),
      connectTimeout: connectTimeout,
      toolTimeout: toolTimeout,
      transportFactory: transportFactory,
    );
  }

  /// Setting key mirroring `ExtensionSwitches.serversKey`.
  static const disabledServersKey = 'claudeCode.disabledMcpServers';

  /// Setting key mirroring `ExtensionSwitches.toolsKey`.
  static const disabledToolsKey = 'claudeCode.disabledMcpTools';

  static const defaultConnectTimeoutMs = 30000;
  static const defaultToolTimeoutMs = 600000;

  /// Extracts `mcp__*` deny rules from `settings['permissions']['deny']`.
  static Set<String> deniedRulesFromSettings(Map<String, Object?> settings) {
    final permissions = asMap(settings['permissions']);
    final out = <String>{};
    for (final raw in asList(permissions['deny'])) {
      if (raw is String && raw.startsWith('mcp__')) {
        out.add(raw);
      }
    }
    return out;
  }

  /// Extracts disabled MCP server names from `claudeCode.disabledMcpServers`.
  static Set<String> disabledServersFromSettings(
    Map<String, Object?> settings,
  ) => {
    for (final raw in asList(settings[disabledServersKey]))
      if (raw is String && raw.isNotEmpty) raw,
  };

  /// Extracts disabled MCP tool names from `claudeCode.disabledMcpTools`.
  static Map<String, Set<String>> disabledToolsFromSettings(
    Map<String, Object?> settings,
  ) {
    final out = <String, Set<String>>{};
    for (final MapEntry(:key, :value) in asMap(
      settings[disabledToolsKey],
    ).entries) {
      final tools = {
        for (final raw in asList(value))
          if (raw is String && raw.isNotEmpty) raw,
      };
      if (tools.isNotEmpty) out[key] = tools;
    }
    return out;
  }

  final String cwd;
  final Map<String, String> _environment;
  final Map<String, String> _commandEnvironment;
  final List<String> _roots;
  final McpOAuth? _oauth;
  final Set<String> _projectDisabledServers;
  final Duration _connectTimeout;
  final Duration _toolTimeout;
  final McpTransportFactory _transportFactory;

  final Map<String, _BridgedServer> _servers = {};
  Set<String> _disabledServers;
  Map<String, Set<String>> _disabledTools;
  Set<String> _deniedRules;
  bool _closed = false;

  bool get isClosed => _closed;

  /// All discovered non-SDK MCP server names in precedence order.
  List<String> get serverNames => List<String>.unmodifiable(_servers.keys);

  /// Discovered server names that are not currently disabled.
  List<String> get enabledServerNames => List<String>.unmodifiable([
    for (final name in _servers.keys)
      if (!isServerDisabled(name)) name,
  ]);

  /// Whether [name] is disabled by project config or active switch/deny rules.
  bool isServerDisabled(String name) {
    if (_projectDisabledServers.contains(name)) return true;
    if (_disabledServers.contains(name)) return true;
    final norm = mcpNormalize(name);
    if (_disabledServers.contains(norm)) return true;
    return _deniedRules.contains('mcp__$norm');
  }

  /// Whether [tool] on [server] is disabled.
  bool isToolDisabled(String server, String tool) {
    if (isServerDisabled(server)) return true;
    final byExact = _disabledTools[server];
    if (byExact != null && byExact.contains(tool)) return true;
    final normServer = mcpNormalize(server);
    final normTool = mcpNormalize(tool);
    final byNorm = _disabledTools[normServer];
    if (byNorm != null &&
        (byNorm.contains(tool) || byNorm.contains(normTool))) {
      return true;
    }
    return _deniedRules.contains(mcpToolName(server, tool));
  }

  /// Replaces the supplied dynamic disable filters (preserving project-level
  /// `disabledMcpServers`). Any server that becomes disabled is immediately
  /// disconnected.
  void updateDisabled({
    Set<String>? disabledServers,
    Map<String, Set<String>>? disabledTools,
    Set<String>? deniedRules,
  }) {
    if (disabledServers != null) {
      _disabledServers = Set<String>.of(disabledServers);
    }
    if (disabledTools != null) {
      _disabledTools = _copyToolSets(disabledTools);
    }
    if (deniedRules != null) {
      _deniedRules = Set<String>.of(deniedRules);
    }
    for (final entry in _servers.values) {
      final disabled = isServerDisabled(entry.server.name);
      if (disabled) {
        entry.authentication = null;
        entry.server
          ..status = 'disabled'
          ..error = null;
        unawaited(_disconnect(entry));
      } else if (entry.server.status == 'disabled') {
        entry.server
          ..status = 'pending'
          ..error = null;
      }
    }
  }

  /// Updates disable filters from an `apply_flag_settings` payload (supporting
  /// both `permissions.deny` `mcp__*` rules and `claudeCode.disabledMcp*`).
  void applyFlagSettings(Map<String, Object?> settings) {
    final hasPerms = settings.containsKey('permissions');
    final hasServers = settings.containsKey(disabledServersKey);
    final hasTools = settings.containsKey(disabledToolsKey);
    if (!hasPerms && !hasServers && !hasTools) return;
    updateDisabled(
      deniedRules: hasPerms ? deniedRulesFromSettings(settings) : null,
      disabledServers: hasServers
          ? disabledServersFromSettings(settings)
          : (hasPerms ? const {} : null),
      disabledTools: hasTools
          ? disabledToolsFromSettings(settings)
          : (hasPerms ? const {} : null),
    );
  }

  /// Signs in with the credential provider used by this bridge, then reconnects
  /// the upstream before asking the consumer to rediscover its tools.
  Future<Uri> authenticate(
    String name, {
    required FutureOr<void> Function(Object? error, bool Function() isCurrent)
    onComplete,
  }) async {
    final entry = _servers[name];
    final oauth = _oauth;
    final url = entry?.server.urlIn(_environment);
    if (_closed ||
        entry == null ||
        oauth == null ||
        url == null ||
        isServerDisabled(name)) {
      throw StateError('MCP server unavailable');
    }
    if (entry.authentication != null) {
      throw StateError('MCP sign-in already in progress');
    }
    final attempt = entry.authentication = Object();
    bool active() =>
        !_closed &&
        !isServerDisabled(name) &&
        identical(entry.authentication, attempt);
    try {
      return await oauth.begin(
        name,
        url,
        resourceMetadata: entry.server.resourceMetadata,
        isCurrent: active,
        onSignedIn: (error) {
          unawaited(() async {
            if (!active()) return;
            Object? failure = error;
            try {
              if (error != null) {
                entry.server
                  ..status = 'needs-auth'
                  ..error = 'MCP sign-in failed';
              } else {
                try {
                  await entry.connecting;
                } on Object {
                  // The unauthorized connection may still be finishing.
                }
                if (!active()) return;
                await _disconnect(entry);
                if (!active()) return;
                await _ensureConnected(entry);
              }
            } on Object catch (error) {
              failure = error;
            }
            try {
              if (active()) await onComplete(failure, active);
            } finally {
              if (identical(entry.authentication, attempt)) {
                entry.authentication = null;
              }
            }
          }());
        },
      );
    } on Object catch (error) {
      final notify = active();
      try {
        if (notify) {
          entry.server
            ..status = 'needs-auth'
            ..error = 'MCP sign-in failed';
          await onComplete(error, active);
        }
      } finally {
        if (identical(entry.authentication, attempt)) {
          entry.authentication = null;
        }
      }
      rethrow;
    }
  }

  /// Handles one JSON-RPC 2.0 message for [serverName] (compatible with
  /// `McpHandler`). Returns `null` for notifications.
  Future<Map<String, Object?>?> handleMessage(
    String serverName,
    Map<String, Object?> message,
  ) async {
    final id = message['id'];
    final hasId = id != null;
    if (_closed) {
      return hasId ? _errorResponse(id, -32000, 'MCP bridge is closed') : null;
    }
    final entry = _servers[serverName];
    if (entry == null) {
      return hasId
          ? _errorResponse(id, -32000, 'Unknown MCP server "$serverName"')
          : null;
    }
    if (isServerDisabled(serverName)) {
      return hasId
          ? _errorResponse(id, -32000, 'MCP server "$serverName" is disabled')
          : null;
    }
    final method = asString(message['method']);
    if (method == null || method.isEmpty) {
      return hasId
          ? _errorResponse(id, -32600, 'Invalid JSON-RPC request')
          : null;
    }
    final hasParams = message.containsKey('params') && message['params'] is Map;
    final params = hasParams
        ? asMap(message['params'])
        : const <String, Object?>{};

    if (method == 'tools/call') {
      final toolName = asString(params['name']);
      if (toolName != null && isToolDisabled(serverName, toolName)) {
        return hasId
            ? _errorResponse(
                id,
                -32000,
                'MCP tool "$toolName" on server "$serverName" is disabled',
              )
            : null;
      }
    }

    // The bridge completes `notifications/initialized` during its own lazy
    // handshake; swallow duplicate client notifications once connected.
    if (!hasId &&
        method == 'notifications/initialized' &&
        (entry.peer != null || entry.connecting != null)) {
      return null;
    }

    final JsonRpcPeer peer;
    try {
      peer = await _ensureConnected(
        entry,
        clientInitParams: method == 'initialize' ? params : null,
      );
    } on McpUnauthorized {
      return hasId
          ? _errorResponse(
              id,
              401,
              'Authentication required for MCP server "$serverName"',
            )
          : null;
    } on JsonRpcError catch (error) {
      return hasId
          ? _errorResponse(
              id,
              error.code ?? -32603,
              _sanitizeText(entry, error.message),
            )
          : null;
    } on Object catch (error) {
      return hasId
          ? _errorResponse(id, -32603, _sanitizeText(entry, '$error'))
          : null;
    }

    if (_closed) {
      return hasId ? _errorResponse(id, -32000, 'MCP bridge is closed') : null;
    }
    if (isServerDisabled(serverName)) {
      return hasId
          ? _errorResponse(id, -32000, 'MCP server "$serverName" is disabled')
          : null;
    }
    if (method == 'tools/call') {
      final toolName = asString(params['name']);
      if (toolName != null && isToolDisabled(serverName, toolName)) {
        return hasId
            ? _errorResponse(
                id,
                -32000,
                'MCP tool "$toolName" on server "$serverName" is disabled',
              )
            : null;
      }
    }

    if (method == 'initialize') {
      if (!hasId) return null;
      return {
        'jsonrpc': '2.0',
        'id': id,
        'result': entry.initResult ?? const <String, Object?>{},
      };
    }

    if (!hasId) {
      await peer.notify(method, hasParams ? params : null).catchError((_) {});
      return null;
    }

    final timeout = method == 'tools/call' ? _toolTimeout : _connectTimeout;
    try {
      final result = await peer.request(
        method,
        hasParams ? params : null,
        timeout,
      );
      if (method == 'tools/list') {
        return {
          'jsonrpc': '2.0',
          'id': id,
          'result': _filterToolsList(entry, params, result),
        };
      }
      return {'jsonrpc': '2.0', 'id': id, 'result': result};
    } on McpUnauthorized catch (error) {
      entry.server
        ..status = 'needs-auth'
        ..resourceMetadata = error.resourceMetadata
        ..error = null;
      return _errorResponse(
        id,
        401,
        'Authentication required for MCP server "$serverName"',
      );
    } on JsonRpcError catch (error) {
      return _errorResponse(
        id,
        error.code ?? -32603,
        _sanitizeText(entry, error.message),
      );
    } on Object catch (error) {
      return _errorResponse(id, -32603, _sanitizeText(entry, '$error'));
    }
  }

  /// Returns `mcp_status`-compatible status entries for all discovered bridged
  /// servers (omitting secrets/env/headers/query and filtering disabled tools).
  List<Map<String, Object?>> statuses() => [
    for (final entry in _servers.values) _statusOf(entry),
  ];

  Map<String, Object?> _statusOf(_BridgedServer entry) {
    final server = entry.server;
    final status = isServerDisabled(server.name) ? 'disabled' : server.status;
    final safeUrl = _redactedUrl(asString(server.config['url']));
    return {
      'name': server.name,
      'status': status,
      'scope': server.scope,
      if (server.serverInfo.isNotEmpty)
        'serverInfo': {
          'name': server.serverInfo['name'],
          'version': server.serverInfo['version'],
        },
      'tools': [
        for (final tool in server.tools)
          if (asString(tool['name']) case final toolName?
              when !isToolDisabled(server.name, toolName))
            {
              'name': toolName,
              if (tool['annotations'] != null)
                'annotations': tool['annotations'],
            },
      ],
      'error': ?server.error,
      'config': {'type': server.type, 'url': ?safeUrl},
    };
  }

  Map<String, Object?> _filterToolsList(
    _BridgedServer entry,
    Map<String, Object?> params,
    Map<String, Object?> result,
  ) {
    final rawTools = result['tools'];
    if (rawTools is! List) return result;
    final parsed = [for (final item in rawTools) asMap(item)];
    if (asString(params['cursor']) == null) {
      entry.server.tools = parsed;
    } else if (parsed.isNotEmpty) {
      final existing = {
        for (final tool in entry.server.tools) ?asString(tool['name']),
      };
      entry.server.tools = [
        ...entry.server.tools,
        for (final tool in parsed)
          if (asString(tool['name']) case final n? when existing.add(n)) tool,
      ];
    }
    final filtered = <Object?>[
      for (final item in rawTools)
        if (item is Map &&
            asString(item['name']) is String &&
            isToolDisabled(entry.server.name, asString(item['name'])!))
          ...const <Object?>[]
        else
          item,
    ];
    return {...result, 'tools': filtered};
  }

  Future<JsonRpcPeer> _ensureConnected(
    _BridgedServer entry, {
    Map<String, Object?>? clientInitParams,
  }) {
    if (entry.connecting case final inFlight?) return inFlight;
    if (entry.peer case final peer?
        when !peer.closed && entry.initResult != null) {
      return Future.value(peer);
    }
    Future<JsonRpcPeer>? created;
    final future = _connect(entry, clientInitParams: clientInitParams)
        .whenComplete(() {
          if (identical(entry.connecting, created)) {
            entry.connecting = null;
          }
        });
    created = future;
    return entry.connecting = future;
  }

  Future<JsonRpcPeer> _connect(
    _BridgedServer entry, {
    Map<String, Object?>? clientInitParams,
  }) async {
    final server = entry.server;
    await _disconnect(entry);
    if (_closed) throw const JsonRpcError('MCP bridge is closed', code: -32000);
    if (isServerDisabled(server.name)) {
      server.status = 'disabled';
      throw JsonRpcError(
        'MCP server "${server.name}" is disabled',
        code: -32000,
      );
    }
    server
      ..status = 'pending'
      ..error = null;
    try {
      final transport = entry.transport = _transportFactory(
        server,
        environment: _environment,
        commandEnvironment: _commandEnvironment,
        cwd: cwd,
        oauth: _oauth,
      );
      final peer = entry.peer = JsonRpcPeer(
        transport.send,
        onRequest: (method, params) => _handleServerRequest(method, params),
      );
      entry.subscription = transport.messages.listen(
        peer.receive,
        onError: (Object error) {
          if (entry.peer != peer) return;
          peer.close(_sanitizeText(entry, '$error'));
        },
        onDone: () {
          if (entry.peer != peer) return;
          peer.close('the server closed the connection');
          entry
            ..peer = null
            ..transport = null
            ..subscription = null
            ..initResult = null;
          if (server.status == 'connected') {
            server
              ..status = 'failed'
              ..error = _sanitizeText(
                entry,
                transport.detail ?? 'The connection closed',
              );
          }
        },
      );
      await transport.start().timeout(
        _connectTimeout,
        onTimeout: () => throw JsonRpcTimeout('connect', _connectTimeout),
      );
      if (entry.peer != peer || _closed || isServerDisabled(server.name)) {
        if (entry.peer == peer || entry.transport == transport) {
          await _disconnect(entry);
        }
        throw JsonRpcError(
          _closed
              ? 'MCP bridge is closed'
              : isServerDisabled(server.name)
              ? 'MCP server "${server.name}" is disabled'
              : 'MCP server "${server.name}" disconnected',
          code: -32000,
        );
      }
      final protocolVersion =
          asString(clientInitParams?['protocolVersion']) ?? mcpProtocolVersion;
      final clientInfo = asMap(clientInitParams?['clientInfo']);
      final init = await peer.request('initialize', {
        'protocolVersion': protocolVersion,
        'capabilities': {
          'roots': {'listChanged': false},
        },
        'clientInfo': clientInfo.isNotEmpty
            ? clientInfo
            : const {'name': 'baocode-mcp-bridge', 'version': '1.0.0'},
      }, _connectTimeout);
      if (entry.peer != peer || _closed || isServerDisabled(server.name)) {
        if (entry.peer == peer || entry.transport == transport) {
          await _disconnect(entry);
        }
        throw JsonRpcError(
          _closed
              ? 'MCP bridge is closed'
              : isServerDisabled(server.name)
              ? 'MCP server "${server.name}" is disabled'
              : 'MCP server "${server.name}" disconnected',
          code: -32000,
        );
      }
      if (transport case final StreamableHttpTransport http) {
        http.protocolVersion =
            asString(init['protocolVersion']) ?? mcpProtocolVersion;
      }
      entry.initResult = init;
      server
        ..serverInfo = asMap(init['serverInfo'])
        ..capabilities = asMap(init['capabilities'])
        ..instructions = asText(init['instructions'])
        ..status = 'connected'
        ..error = null;
      await peer.notify('notifications/initialized').catchError((_) {});
      return peer;
    } on McpUnauthorized catch (error) {
      server
        ..status = 'needs-auth'
        ..resourceMetadata = error.resourceMetadata
        ..error = null;
      await _disconnect(entry);
      rethrow;
    } on Object catch (error) {
      final detail = entry.transport?.detail;
      final raw = detail == null || detail.isEmpty
          ? '$error'
          : '$error\n$detail';
      server
        ..status = isServerDisabled(server.name) ? 'disabled' : 'failed'
        ..error = isServerDisabled(server.name)
            ? null
            : _sanitizeText(entry, raw);
      await _disconnect(entry);
      rethrow;
    }
  }

  Future<Object?> _handleServerRequest(
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'ping':
        return const <String, Object?>{};
      case 'roots/list':
        return {
          'roots': [
            for (final dir in _roots)
              {'uri': Uri.directory(dir).toString(), 'name': p.basename(dir)},
          ],
        };
      default:
        throw JsonRpcError('Method not found: $method', code: -32601);
    }
  }

  Future<void> _disconnect(_BridgedServer entry) async {
    final sub = entry.subscription;
    final transport = entry.transport;
    final peer = entry.peer;
    entry
      ..subscription = null
      ..transport = null
      ..peer = null
      ..initResult = null;
    peer?.close('disconnected');
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    if (transport != null) {
      try {
        await transport.close();
      } on Object {
        // Already gone.
      }
    }
  }

  /// Closes all active upstream transports and prevents new requests.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final entry in _servers.values) {
      entry.authentication = null;
    }
    await Future.wait([
      for (final entry in _servers.values) _disconnect(entry),
    ]);
  }

  List<String> _secretValues(_BridgedServer entry) {
    final cached = entry.secrets;
    if (cached != null) return cached;
    final values = <String>{};
    void collect(Object? map) {
      for (final value in asMap(map).values) {
        if (value == null) continue;
        final raw = '$value';
        final expanded = McpManager.expandEnv(raw, _environment);
        for (final candidate in [raw, expanded]) {
          final trimmed = candidate.trim();
          if (trimmed.length >= 6) values.add(trimmed);
          final bearer = RegExp(
            r'^(?:Bearer|Basic)\s+(\S+)$',
            caseSensitive: false,
          ).firstMatch(trimmed);
          if (bearer != null && bearer[1]!.length >= 4) {
            values.add(bearer[1]!);
          }
        }
      }
    }

    collect(entry.server.config['env']);
    collect(entry.server.config['headers']);
    final url = entry.server.urlIn(_environment);
    if (url != null) {
      if (url.userInfo.isNotEmpty) values.add(url.userInfo);
      if (url.query.isNotEmpty) {
        values.add(url.query);
        for (final v in url.queryParameters.values) {
          if (v.length >= 6) values.add(v);
        }
      }
    }
    final sorted = values.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    return entry.secrets = sorted;
  }

  String _sanitizeText(_BridgedServer entry, String text) {
    var out = text;
    for (final secret in _secretValues(entry)) {
      if (out.contains(secret)) {
        out = out.replaceAll(secret, '[REDACTED]');
      }
    }
    out = out
        .replaceAllMapped(
          RegExp(r'(Bearer|Basic)\s+\S+', caseSensitive: false),
          (m) => '${m[1]} [REDACTED]',
        )
        .replaceAll(RegExp(r'://[^/\s@]+@'), '://[REDACTED]@')
        .replaceAllMapped(
          RegExp(r'(authorization\s*[:=]\s*)[^\r\n,;]+', caseSensitive: false),
          (m) => '${m[1]}[REDACTED]',
        );
    return out;
  }

  static String? _redactedUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      return raw.split('?').first.split('#').first;
    }
    return uri
        .replace(userInfo: '', query: uri.hasQuery ? '' : null, fragment: null)
        .toString()
        .replaceFirst(RegExp(r'\?$'), '');
  }

  static Map<String, Object?> _errorResponse(
    Object id,
    int code,
    String message,
  ) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  static Duration _envTimeout(
    Map<String, String> env,
    String name,
    int fallbackMs,
  ) => Duration(milliseconds: asInt(env[name]) ?? fallbackMs);

  static Map<String, Set<String>> _copyToolSets(Map<String, Set<String>> src) =>
      {for (final MapEntry(:key, :value) in src.entries) key: Set.of(value)};

  static Map<String, Set<String>> _mergeToolSets(
    Map<String, Set<String>> a,
    Map<String, Set<String>> b,
  ) {
    final out = _copyToolSets(a);
    for (final MapEntry(:key, :value) in b.entries) {
      (out[key] ??= <String>{}).addAll(value);
    }
    return out;
  }

  static McpTransport _defaultTransportFactory(
    McpServer server, {
    required Map<String, String> environment,
    required Map<String, String> commandEnvironment,
    required String cwd,
    McpOAuth? oauth,
  }) => McpManager.createTransport(
    server,
    environment: environment,
    commandEnvironment: commandEnvironment,
    cwd: cwd,
    oauth: oauth,
  );
}

class _BridgedServer {
  _BridgedServer(this.server);

  final McpServer server;
  McpTransport? transport;
  JsonRpcPeer? peer;
  StreamSubscription<Map<String, Object?>>? subscription;
  Future<JsonRpcPeer>? connecting;
  Map<String, Object?>? initResult;
  List<String>? secrets;
  Object? authentication;
}
