import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../util/json.dart';
import 'mcp_bridge.dart';
import 'mcp_manager.dart';
import 'mcp_pool.dart';
import 'mcp_schema_cache.dart';

/// Header sent by authenticated BaoCode clients (`McpManager.reconnect`) to
/// invalidate cached schema and force a fresh upstream reconnect for that
/// session's server.
const hubMcpReconnectHeader = 'x-baocode-mcp-reconnect';

/// Header sent by authenticated BaoCode clients (`McpManager.toggle`) to sync
/// per-project `~/.claude.json` enable/disable state (`enable` or `disable`)
/// without bypassing Customize/policy `disabledServers` or `deniedRules`.
const hubMcpProjectToggleHeader = 'x-baocode-mcp-project-toggle';

/// Loopback-only HTTP server serving a shared [McpPool] at authenticated
/// per-session routes `/mcp/<token>/<sessionKey>/<encodedServerName>`.
///
/// Runs inside [HostMcpHub]'s dedicated background isolate in production and
/// can be instantiated directly in unit tests with injected transports/clocks.
class HostMcpHubServer {
  HostMcpHubServer._(this._server, this.token, this.pool) {
    _server.listen(_serve);
  }

  /// Opens a loopback-only (`127.0.0.1`) HTTP MCP hub server on [port] (`0`
  /// for an ephemeral port).
  static Future<HostMcpHubServer> open({
    int port = 0,
    String? token,
    McpPool? pool,
    String? schemaCacheFile,
    Duration idleTimeout = McpPool.defaultIdleTimeout,
    DateTime Function()? now,
    McpTransportFactory? transportFactory,
  }) async {
    final effectivePool =
        pool ??
        McpPool(
          schemaCache: McpSchemaCache(filePath: schemaCacheFile, now: now),
          idleTimeout: idleTimeout,
          now: now,
          transportFactory: transportFactory,
        );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    return HostMcpHubServer._(server, token ?? newToken(), effectivePool);
  }

  static String newToken({int bytes = 24}) {
    final random = Random.secure();
    return [
      for (var i = 0; i < bytes; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  static const int _maxBodyBytes = 16 * 1024 * 1024;

  final HttpServer _server;
  final String token;
  final McpPool pool;
  bool _closed = false;

  int get port => _server.port;

  bool get isClosed => _closed;

  /// Builds the authenticated Streamable HTTP endpoint URL for ([sessionKey],
  /// [serverName]).
  Uri endpointUrl(String sessionKey, String serverName) => Uri(
    scheme: 'http',
    host: '127.0.0.1',
    port: port,
    path: '/mcp/$token/$sessionKey/${Uri.encodeComponent(serverName)}',
  );

  /// Authorization headers required by every request to this hub.
  Map<String, String> get headers => {'Authorization': 'Bearer $token'};

  /// Builds an [McpManager]-compatible Streamable HTTP config map pointing at
  /// this hub's per-session route, tagging `baocodeHub: true` so status redacts
  /// the loopback token and `reconnect()` sends [hubMcpReconnectHeader].
  Map<String, Object?> serverConfigFor(
    String sessionKey,
    String serverName, {
    required String scope,
    required String originalType,
  }) => {
    'type': 'http',
    'url': endpointUrl(sessionKey, serverName).toString(),
    'headers': headers,
    'scope': scope,
    'originalType': originalType,
    'baocodeHub': true,
  };

  /// Closes the HTTP listener and tears down every pooled upstream transport.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait([
      _server.close(force: true).catchError((Object _) {}),
      pool.close().catchError((Object _) {}),
    ]);
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      if (_closed) {
        response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final auth = request.headers.value(HttpHeaders.authorizationHeader);
      if (auth == null ||
          !auth.startsWith('Bearer ') ||
          !_constantTimeEquals(auth.substring(7), token)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final segments = request.uri.pathSegments;
      if (segments.length != 4 ||
          segments[0] != 'mcp' ||
          !_constantTimeEquals(segments[1], token)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final sessionKey = segments[2];
      // `Uri.pathSegments` is already percent-decoded once; avoid a second
      // `Uri.decodeComponent` that would corrupt server names containing `%XX`.
      final serverName = segments[3];
      if (sessionKey.isEmpty ||
          serverName.isEmpty ||
          !pool.hasSessionServer(sessionKey, serverName)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }

      final projectToggle = request.headers.value(hubMcpProjectToggleHeader);
      if (projectToggle == 'enable') {
        pool.setProjectServerEnabled(sessionKey, serverName, true);
      } else if (projectToggle == 'disable') {
        pool.setProjectServerEnabled(sessionKey, serverName, false);
      }

      switch (request.method) {
        case 'POST':
          final bytes = await _readBoundedBytes(request, _maxBodyBytes);
          if (bytes == null) {
            response.statusCode = HttpStatus.requestEntityTooLarge;
            return;
          }
          final body = jsonDecode(utf8.decode(bytes));
          final forceReconnect =
              request.headers.value(hubMcpReconnectHeader) == '1';
          final reply = await _dispatch(
            sessionKey,
            serverName,
            body,
            forceReconnect: forceReconnect,
          );
          if (reply == null) {
            response.statusCode = HttpStatus.accepted;
            return;
          }
          final encoded = utf8.encode(jsonEncode(reply));
          response.headers
            ..contentType = ContentType.json
            ..contentLength = encoded.length;
          response.add(encoded);
        case 'DELETE':
          response.statusCode = HttpStatus.ok;
        default:
          response.statusCode = HttpStatus.methodNotAllowed;
      }
    } on Object {
      response.statusCode = HttpStatus.badRequest;
    } finally {
      await response.close().catchError((Object _) {});
    }
  }

  Future<Object?> _dispatch(
    String sessionKey,
    String serverName,
    Object? body, {
    required bool forceReconnect,
  }) async {
    if (body is List) {
      final replies = <Map<String, Object?>>[];
      for (final item in body) {
        if (item is! Map) continue;
        final msg = item.cast<String, Object?>();
        final reply = await pool.handleMessage(
          sessionKey,
          serverName,
          msg,
          forceReconnect: forceReconnect,
        );
        if (msg['id'] != null && reply != null) {
          replies.add(reply);
        }
      }
      return replies.isEmpty ? null : replies;
    }
    if (body is! Map) throw const FormatException('Not JSON-RPC');
    final msg = body.cast<String, Object?>();
    final reply = await pool.handleMessage(
      sessionKey,
      serverName,
      msg,
      forceReconnect: forceReconnect,
    );
    return msg['id'] == null ? null : reply;
  }

  static Future<List<int>?> _readBoundedBytes(
    HttpRequest request,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in request) {
      total += chunk.length;
      if (total > maxBytes) return null;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static bool _constantTimeEquals(String a, String b) {
    final aUnits = a.codeUnits;
    final bUnits = b.codeUnits;
    var diff = aUnits.length ^ bUnits.length;
    final len = aUnits.length < bUnits.length ? aUnits.length : bUnits.length;
    for (var i = 0; i < len; i++) {
      diff |= aUnits[i] ^ bUnits[i];
    }
    return diff == 0;
  }
}

/// Active per-session lease registered on a [HostMcpHub].
///
/// Disposing the lease immediately revokes its `/mcp/<token>/<sessionKey>/*`
/// HTTP routes on the hub isolate and decrements upstream pool refCounts.
class HostMcpSessionLease {
  HostMcpSessionLease._({
    required this._hub,
    required this.sessionKey,
    required this.hubServerConfigs,
    required this.endpoints,
  });

  final HostMcpHub _hub;

  /// High-entropy per-session route key.
  final String sessionKey;

  /// `EngineOptions.hubMcpServers`-compatible configs keyed by server name.
  final Map<String, Map<String, Object?>> hubServerConfigs;

  /// Plugin-host `mcpServers` entries (`{name, url, headers}`) for enabled
  /// servers registered under this lease.
  final List<Map<String, Object?>> endpoints;

  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// Updates dynamic server/tool disable filters for this session.
  Future<void> updateFilters({
    Set<String>? projectDisabledServers,
    Set<String>? disabledServers,
    Map<String, Set<String>>? disabledTools,
    Set<String>? deniedRules,
  }) {
    if (_disposed) return Future.value();
    return _hub._updateSessionFilters(
      sessionKey,
      projectDisabledServers: projectDisabledServers,
      disabledServers: disabledServers,
      disabledTools: disabledTools,
      deniedRules: deniedRules,
    );
  }

  /// Toggles whether [serverName] is enabled in this session's project
  /// (`~/.claude.json` `projects[cwd].disabledMcpServers`).
  Future<void> setProjectServerEnabled(String serverName, bool enabled) {
    if (_disposed) return Future.value();
    return _hub._setProjectServerEnabled(sessionKey, serverName, enabled);
  }

  /// Invalidates cached schema and forces a fresh upstream reconnect for
  /// [serverName].
  Future<void> reconnect(String serverName) {
    if (_disposed) return Future.value();
    return _hub._reconnectServer(sessionKey, serverName);
  }

  /// Returns `mcp_status`-compatible status entries for this session without
  /// spawning any upstream process.
  Future<List<Map<String, Object?>>> statuses() {
    if (_disposed) return Future.value(const []);
    return _hub._statuses(sessionKey);
  }

  /// Revokes this session's routes and decrements upstream refCounts.
  /// Idempotent.
  Future<void> dispose() {
    if (_disposed) return Future.value();
    _disposed = true;
    return _hub._unregisterSession(sessionKey);
  }
}

/// Host-wide MCP hub running its loopback HTTP server and pooled upstream MCP
/// processes inside a **single dedicated background `Isolate`**.
///
/// Zero `Process.start`, `HttpServer`, or schema cache disk I/O runs on the
/// caller (UI) isolate. Spawns lazily on first [registerSession], coalescing
/// concurrent session registrations onto the same hub isolate.
class HostMcpHub {
  HostMcpHub({
    this.schemaCacheFile,
    this.idleTimeout = McpPool.defaultIdleTimeout,
    this.connectTimeout = McpPool.defaultConnectTimeout,
    this.toolTimeout = McpPool.defaultToolTimeout,
  });

  final String? schemaCacheFile;
  final Duration idleTimeout;
  final Duration connectTimeout;
  final Duration toolTimeout;

  Isolate? _isolate;
  SendPort? _sendPort;
  ReceivePort? _responses;
  ReceivePort? _exits;
  Completer<void>? _exited;
  Future<SendPort>? _starting;
  int _nextReqId = 0;
  final Map<int, Completer<Object?>> _pending = {};
  bool _closed = false;

  bool get isRunning => _sendPort != null && !_closed;

  /// Registers a session's MCP servers on the hub isolate and returns a
  /// [HostMcpSessionLease] containing loopback HTTP endpoints and configs.
  ///
  /// Spawns zero upstream MCP child processes.
  Future<HostMcpSessionLease> registerSession({
    required String cwd,
    required Map<String, McpServer> servers,
    Map<String, String> environment = const {},
    Map<String, String> commandEnvironment = const {},
    List<String> roots = const [],
    String? oauthStoreFile,
    Set<String> projectDisabledServers = const {},
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String> deniedRules = const {},
    String? sessionKey,
  }) async {
    final key = sessionKey ?? HostMcpHubServer.newToken(bytes: 16);
    final result = await _rpc('registerSession', {
      'sessionKey': key,
      'cwd': cwd,
      'roots': roots,
      'environment': environment,
      'commandEnvironment': commandEnvironment,
      'oauthStoreFile': ?oauthStoreFile,
      'projectDisabledServers': projectDisabledServers.toList(),
      'disabledServers': disabledServers.toList(),
      'disabledTools': {
        for (final MapEntry(:key, :value) in disabledTools.entries)
          key: value.toList(),
      },
      'deniedRules': deniedRules.toList(),
      'servers': {
        for (final MapEntry(:key, :value) in servers.entries)
          if (value.type != 'sdk')
            key: {
              'name': value.name,
              'scope': value.scope,
              'config': value.config,
            },
      },
    });
    final map = asMap(result);
    final rawConfigs = asMap(map['hubServerConfigs']);
    final hubServerConfigs = <String, Map<String, Object?>>{
      for (final MapEntry(:key, :value) in rawConfigs.entries)
        key: asMap(value),
    };
    final endpoints = <Map<String, Object?>>[
      for (final item in asList(map['endpoints'])) asMap(item),
    ];
    return HostMcpSessionLease._(
      hub: this,
      sessionKey: key,
      hubServerConfigs: hubServerConfigs,
      endpoints: endpoints,
    );
  }

  /// Returns live pool counters from the hub isolate.
  Future<McpPoolStats> stats() async {
    if (_sendPort == null || _closed) {
      return const McpPoolStats(
        sessionCount: 0,
        poolEntryCount: 0,
        liveUpstreamCount: 0,
        cachedSchemaCount: 0,
      );
    }
    final map = asMap(await _rpc('stats', const {}));
    return McpPoolStats(
      sessionCount: asInt(map['sessionCount']) ?? 0,
      poolEntryCount: asInt(map['poolEntryCount']) ?? 0,
      liveUpstreamCount: asInt(map['liveUpstreamCount']) ?? 0,
      cachedSchemaCount: asInt(map['cachedSchemaCount']) ?? 0,
    );
  }

  /// Shuts down the hub isolate, closes the loopback HTTP server, and
  /// terminates every pooled MCP subprocess tree (`WindowsChildJob` +
  /// `killTree`). Safe to call repeatedly.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final starting = _starting;
    if (starting != null) {
      try {
        await starting.timeout(const Duration(seconds: 5));
      } on Object {
        // Proceeding to kill/cleanup.
      }
    }
    final port = _sendPort;
    final isolate = _isolate;
    final exited = _exited;
    if (port != null) {
      try {
        await _sendRaw(
          port,
          'close',
          const {},
        ).timeout(const Duration(seconds: 12));
      } on Object {
        // Isolate may already have exited or timed out.
      }
    }
    if (exited != null && !exited.isCompleted) {
      await exited.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          isolate?.kill(priority: Isolate.immediate);
        },
      );
    } else if (isolate != null) {
      isolate.kill(priority: Isolate.immediate);
    }
    _cleanupPorts('MCP hub closed');
  }

  Future<void> _unregisterSession(String sessionKey) async {
    if (_closed || _sendPort == null) return;
    try {
      await _rpc('unregisterSession', {'sessionKey': sessionKey});
    } on Object {
      // Hub already closed or exited.
    }
  }

  Future<void> _updateSessionFilters(
    String sessionKey, {
    Set<String>? projectDisabledServers,
    Set<String>? disabledServers,
    Map<String, Set<String>>? disabledTools,
    Set<String>? deniedRules,
  }) async {
    if (_closed || _sendPort == null) return;
    try {
      await _rpc('updateSessionFilters', {
        'sessionKey': sessionKey,
        if (projectDisabledServers != null)
          'projectDisabledServers': projectDisabledServers.toList(),
        if (disabledServers != null)
          'disabledServers': disabledServers.toList(),
        if (disabledTools != null)
          'disabledTools': {
            for (final MapEntry(:key, :value) in disabledTools.entries)
              key: value.toList(),
          },
        if (deniedRules != null) 'deniedRules': deniedRules.toList(),
      });
    } on Object {
      // Hub already closed.
    }
  }

  Future<void> _setProjectServerEnabled(
    String sessionKey,
    String serverName,
    bool enabled,
  ) async {
    if (_closed || _sendPort == null) return;
    try {
      await _rpc('setProjectServerEnabled', {
        'sessionKey': sessionKey,
        'serverName': serverName,
        'enabled': enabled,
      });
    } on Object {
      // Hub already closed.
    }
  }

  Future<void> _reconnectServer(String sessionKey, String serverName) async {
    if (_closed || _sendPort == null) return;
    await _rpc('reconnect', {
      'sessionKey': sessionKey,
      'serverName': serverName,
    });
  }

  Future<List<Map<String, Object?>>> _statuses(String sessionKey) async {
    if (_closed || _sendPort == null) return const [];
    final raw = await _rpc('statuses', {'sessionKey': sessionKey});
    return [for (final item in asList(raw)) asMap(item)];
  }

  Future<Object?> _rpc(String method, Map<String, Object?> params) async {
    if (_closed) throw StateError('HostMcpHub is closed');
    final port = await _ensureStarted();
    if (_closed) throw StateError('HostMcpHub is closed');
    return _sendRaw(port, method, params);
  }

  Future<Object?> _sendRaw(
    SendPort port,
    String method,
    Map<String, Object?> params,
  ) {
    final id = ++_nextReqId;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    port.send({'id': id, 'method': method, 'params': params});
    return completer.future;
  }

  Future<SendPort> _ensureStarted() {
    if (_sendPort case final port?) return Future.value(port);
    if (_starting case final active?) return active;
    late final Future<SendPort> run;
    run = _spawn().whenComplete(() {
      if (identical(_starting, run)) _starting = null;
    });
    return _starting = run;
  }

  Future<SendPort> _spawn() async {
    final responses = ReceivePort();
    final exits = ReceivePort();
    final ready = Completer<SendPort>();
    final exited = Completer<void>();
    responses.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is Map) {
        final id = asInt(message['id']);
        if (id == null) return;
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (message['error'] case final String error) {
          completer.completeError(StateError(error));
        } else {
          completer.complete(message['result']);
        }
      }
    });
    exits.listen((_) {
      if (!exited.isCompleted) exited.complete();
      if (!ready.isCompleted) {
        ready.completeError(StateError('HostMcpHub isolate exited early'));
      }
      _cleanupPorts('HostMcpHub isolate exited');
    });

    final isolate = await Isolate.spawn(
      _hubIsolateMain,
      (
        responses.sendPort,
        {
          'schemaCacheFile': ?schemaCacheFile,
          'idleTimeoutMs': idleTimeout.inMilliseconds,
          'connectTimeoutMs': connectTimeout.inMilliseconds,
          'toolTimeoutMs': toolTimeout.inMilliseconds,
        },
      ),
      debugName: 'baocode-mcp-hub',
      errorsAreFatal: false,
      onExit: exits.sendPort,
    );
    _isolate = isolate;
    _responses = responses;
    _exits = exits;
    _exited = exited;
    final port = await ready.future;
    if (_closed) {
      try {
        await _sendRaw(
          port,
          'close',
          const {},
        ).timeout(const Duration(seconds: 5));
      } on Object {
        // Best-effort graceful close before isolate termination.
      }
      await exited.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          isolate.kill(priority: Isolate.immediate);
        },
      );
      _cleanupPorts('HostMcpHub closed during startup');
      throw StateError('HostMcpHub is closed');
    }
    _sendPort = port;
    return port;
  }

  void _cleanupPorts(String reason) {
    _sendPort = null;
    _isolate = null;
    _responses?.close();
    _responses = null;
    _exits?.close();
    _exits = null;
    if (_exited case final e? when !e.isCompleted) {
      e.complete();
    }
    _exited = null;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError(reason));
      }
    }
    _pending.clear();
  }

  static Future<void> _hubIsolateMain(
    (SendPort, Map<String, Object?>) args,
  ) async {
    final (replyPort, config) = args;
    final inbox = ReceivePort();
    final pool = McpPool(
      schemaCache: McpSchemaCache(filePath: asText(config['schemaCacheFile'])),
      idleTimeout: Duration(
        milliseconds:
            asInt(config['idleTimeoutMs']) ??
            McpPool.defaultIdleTimeout.inMilliseconds,
      ),
      connectTimeout: Duration(
        milliseconds:
            asInt(config['connectTimeoutMs']) ??
            McpPool.defaultConnectTimeout.inMilliseconds,
      ),
      toolTimeout: Duration(
        milliseconds:
            asInt(config['toolTimeoutMs']) ??
            McpPool.defaultToolTimeout.inMilliseconds,
      ),
    );
    final server = await HostMcpHubServer.open(pool: pool);
    replyPort.send(inbox.sendPort);

    await for (final raw in inbox) {
      if (raw is! Map) continue;
      final id = asInt(raw['id']) ?? 0;
      final method = asString(raw['method']) ?? '';
      final params = asMap(raw['params']);
      if (method == 'close') {
        await server.close();
        if (id != 0) replyPort.send({'id': id, 'result': true});
        inbox.close();
        Isolate.exit();
      }
      unawaited(
        _handleIsolateRpc(server, method, params)
            .then((result) {
              if (id != 0) replyPort.send({'id': id, 'result': result});
            })
            .catchError((Object error) {
              if (id != 0) replyPort.send({'id': id, 'error': '$error'});
            }),
      );
    }
  }

  static Future<Object?> _handleIsolateRpc(
    HostMcpHubServer server,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'registerSession':
        final sessionKey = asString(params['sessionKey']) ?? '';
        final cwd = asString(params['cwd']) ?? '';
        final rawServers = asMap(params['servers']);
        final servers = <String, McpServer>{};
        for (final MapEntry(:key, :value) in rawServers.entries) {
          final entry = asMap(value);
          servers[key] = McpServer(
            name: asString(entry['name']) ?? key,
            scope: asString(entry['scope']) ?? 'user',
            config: asMap(entry['config']),
          );
        }
        final disabledTools = <String, Set<String>>{
          for (final MapEntry(:key, :value) in asMap(
            params['disabledTools'],
          ).entries)
            key: {...asList(value).whereType<String>()},
        };
        final env = <String, String>{
          for (final MapEntry(:key, :value) in asMap(
            params['environment'],
          ).entries)
            if (value is String) key: value,
        };
        final cmdEnv = <String, String>{
          for (final MapEntry(:key, :value) in asMap(
            params['commandEnvironment'],
          ).entries)
            if (value is String) key: value,
        };
        final names = server.pool.registerSession(
          McpSessionRegistration(
            sessionKey: sessionKey,
            cwd: cwd,
            servers: servers,
            environment: env,
            commandEnvironment: cmdEnv,
            roots: [...asList(params['roots']).whereType<String>()],
            oauthStoreFile: asText(params['oauthStoreFile']),
            projectDisabledServers: {
              ...asList(params['projectDisabledServers']).whereType<String>(),
            },
            disabledServers: {
              ...asList(params['disabledServers']).whereType<String>(),
            },
            disabledTools: disabledTools,
            deniedRules: {...asList(params['deniedRules']).whereType<String>()},
          ),
        );
        final hubServerConfigs = <String, Map<String, Object?>>{};
        final endpoints = <Map<String, Object?>>[];
        for (final name in names) {
          final srv = servers[name]!;
          final cfg = server.serverConfigFor(
            sessionKey,
            name,
            scope: srv.scope,
            originalType: srv.type,
          );
          hubServerConfigs[name] = cfg;
          // Emit endpoints for every registered server (including those
          // disabled at startup): `McpPool` enforces disabled state dynamically
          // without spawning any process, and mid-session re-enabling works
          // without restarting the host/CLI session.
          endpoints.add({
            'name': name,
            'type': 'http',
            'url': cfg['url'],
            'headers': cfg['headers'],
          });
        }
        return {'hubServerConfigs': hubServerConfigs, 'endpoints': endpoints};
      case 'unregisterSession':
        await server.pool.unregisterSession(
          asString(params['sessionKey']) ?? '',
        );
        return true;
      case 'updateSessionFilters':
        server.pool.updateSessionFilters(
          asString(params['sessionKey']) ?? '',
          projectDisabledServers: params.containsKey('projectDisabledServers')
              ? {
                  ...asList(params['projectDisabledServers'])
                      .whereType<String>(),
                }
              : null,
          disabledServers: params.containsKey('disabledServers')
              ? {...asList(params['disabledServers']).whereType<String>()}
              : null,
          disabledTools: params.containsKey('disabledTools')
              ? {
                  for (final MapEntry(:key, :value) in asMap(
                    params['disabledTools'],
                  ).entries)
                    key: {...asList(value).whereType<String>()},
                }
              : null,
          deniedRules: params.containsKey('deniedRules')
              ? {...asList(params['deniedRules']).whereType<String>()}
              : null,
        );
        return true;
      case 'setProjectServerEnabled':
        server.pool.setProjectServerEnabled(
          asString(params['sessionKey']) ?? '',
          asString(params['serverName']) ?? '',
          params['enabled'] == true,
        );
        return true;
      case 'reconnect':
        await server.pool.reconnect(
          asString(params['sessionKey']) ?? '',
          asString(params['serverName']) ?? '',
        );
        return true;
      case 'statuses':
        return server.pool.statuses(asString(params['sessionKey']) ?? '');
      case 'stats':
        return server.pool.stats().toJson();
      default:
        throw StateError('Unknown HostMcpHub RPC: $method');
    }
  }
}
