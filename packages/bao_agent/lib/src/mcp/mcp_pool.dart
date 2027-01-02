import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../util/json.dart';
import 'jsonrpc.dart';
import 'mcp_bridge.dart';
import 'mcp_manager.dart';
import 'mcp_schema_cache.dart';
import 'oauth.dart';
import 'transports.dart';

/// How an upstream MCP process is shared across sessions in [McpPool].
enum McpPoolScope {
  /// Global/user/plugin/flag server with no workspace-relative paths: one
  /// shared upstream process across every session matching `fingerprint`.
  global,

  /// Project/local server or one referencing `${workspaceFolder}` / relative
  /// paths: shared across sessions in the same normalized `cwd`, isolated
  /// across different projects.
  project,

  /// Explicitly marked non-shareable (`isolated: true`, `shared: false`, or
  /// `pool: false`): dedicated per-session upstream, torn down immediately on
  /// session unregister.
  isolated,
}

/// Canonical pooling identity for one upstream MCP server instance.
class McpPoolKey {
  const McpPoolKey({
    required this.fingerprint,
    required this.scope,
    this.cwd,
    this.sessionKey,
  });

  final String fingerprint;
  final McpPoolScope scope;
  final String? cwd;
  final String? sessionKey;

  /// String map key uniquely identifying this pool bucket.
  String get id => switch (scope) {
    McpPoolScope.global => 'global:$fingerprint',
    McpPoolScope.project => 'project:$fingerprint:${cwd ?? ''}',
    McpPoolScope.isolated => 'isolated:$fingerprint:${sessionKey ?? ''}',
  };

  @override
  bool operator ==(Object other) => other is McpPoolKey && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => id;
}

/// Per-session MCP configuration registered with [McpPool].
class McpSessionRegistration {
  const McpSessionRegistration({
    required this.sessionKey,
    required this.cwd,
    required this.servers,
    this.environment = const {},
    this.commandEnvironment = const {},
    this.roots = const [],
    this.oauthStoreFile,
    this.projectDisabledServers = const {},
    this.disabledServers = const {},
    this.disabledTools = const {},
    this.deniedRules = const {},
  });

  final String sessionKey;
  final String cwd;
  final Map<String, McpServer> servers;
  final Map<String, String> environment;
  final Map<String, String> commandEnvironment;
  final List<String> roots;
  final String? oauthStoreFile;
  final Set<String> projectDisabledServers;
  final Set<String> disabledServers;
  final Map<String, Set<String>> disabledTools;
  final Set<String> deniedRules;
}

/// Snapshot of live [McpPool] metrics for diagnostics and testing.
class McpPoolStats {
  const McpPoolStats({
    required this.sessionCount,
    required this.poolEntryCount,
    required this.liveUpstreamCount,
    required this.cachedSchemaCount,
  });

  final int sessionCount;
  final int poolEntryCount;
  final int liveUpstreamCount;
  final int cachedSchemaCount;

  Map<String, Object?> toJson() => {
    'sessionCount': sessionCount,
    'poolEntryCount': poolEntryCount,
    'liveUpstreamCount': liveUpstreamCount,
    'cachedSchemaCount': cachedSchemaCount,
  };
}

/// Host-wide shared MCP process pool with persistent schema-cached true lazy
/// loading and automatic idle teardown.
///
/// Design invariants:
/// - **0 processes on session start** when a server's `configFingerprint` is
///   present in [schemaCache]: `initialize`, `notifications/initialized`,
///   `tools/list`, `resources/list`, and `prompts/list` are served directly
///   from cache while still enforcing per-session `disabledServers`,
///   `disabledTools`, and `deniedRules`.
/// - **Coalesced cold start**: concurrent requests (cold schema miss or first
///   `tools/call`) targeting the same [McpPoolKey] share a single in-flight
///   connection future so N parallel workers spawn at most 1 upstream process.
/// - **Idle teardown**: once `inFlightCalls == 0` for [idleTimeout] (default 5
///   minutes), the upstream transport is closed (`WindowsChildJob` + `killTree`)
///   while its cached schema remains warm for future sessions.
/// - **Crash recovery**: unexpected upstream exits clear the dead peer/transport
///   so the next `tools/call` transparently spawns a fresh upstream.
class McpPool {
  McpPool({
    McpSchemaCache? schemaCache,
    this.idleTimeout = defaultIdleTimeout,
    this.pressuredIdleTimeout = defaultPressuredIdleTimeout,
    this.maxUpstreams = defaultMaxUpstreams,
    this.connectTimeout = defaultConnectTimeout,
    this.toolTimeout = defaultToolTimeout,
    DateTime Function()? now,
    McpTransportFactory? transportFactory,
  }) : assert(maxUpstreams > 0),
       schemaCache = schemaCache ?? McpSchemaCache(now: now),
       _now = now ?? _utcNow,
       _transportFactory = transportFactory ?? _defaultTransportFactory;

  static const Duration defaultIdleTimeout = Duration(minutes: 5);
  static const Duration defaultPressuredIdleTimeout = Duration(seconds: 60);
  static const int defaultMaxUpstreams = 24;
  static const Duration defaultConnectTimeout = Duration(seconds: 30);
  static const Duration defaultToolTimeout = Duration(seconds: 600);

  /// Per-session, shell-instance, and LLM-model-routing environment variables
  /// excluded from the canonical config fingerprint (and stripped from global
  /// shared upstreams) so sessions using different models or across app
  /// restarts share pooled upstreams and hit the persistent schema cache,
  /// while every other variable in `commandEnvironment` (including project
  /// `settings.env` credentials, proxy, and TLS roots) participates in the
  /// fingerprint.
  static const _volatileEnvKeys = {
    'baocode_session_id',
    'claude_code_session_id',
    'baocode_schedule_url',
    'baocode_schedule_token',
    'shlvl',
    'pwd',
    'oldpwd',
    '_',
    'claudecode',
    'claude_code_entrypoint',
    'claude_code_gateway_hint_headers',
    'claude_code_subagent_model',
    'claude_code_subagent_model_force',
    'claude_code_always_enable_effort',
    'claude_code_disable_nonessential_traffic',
    'claude_code_max_context_tokens',
    'claude_code_max_output_tokens',
    'claude_code_use_bedrock',
    'claude_code_use_vertex',
    'claude_code_use_foundry',
    'anthropic_base_url',
    'anthropic_api_key',
    'anthropic_auth_token',
    'anthropic_model',
    'anthropic_default_opus_model',
    'anthropic_default_fable_model',
    'anthropic_default_sonnet_model',
    'anthropic_default_haiku_model',
    'anthropic_small_fast_model',
    'anthropic_custom_headers',
  };

  static bool _isVolatileEnvKey(String key) {
    final lower = key.toLowerCase();
    return _volatileEnvKeys.contains(lower) ||
        lower.startsWith('baocode_schedule_') ||
        lower.startsWith('baocode_scheduler_');
  }

  static Map<String, String> _stripVolatileEnv(Map<String, String> env) =>
      Map<String, String>.unmodifiable({
        for (final MapEntry(:key, :value) in env.entries)
          if (!_isVolatileEnvKey(key)) key: value,
      });

  final McpSchemaCache schemaCache;
  final Duration idleTimeout;
  final Duration pressuredIdleTimeout;
  final int maxUpstreams;
  final Duration connectTimeout;
  final Duration toolTimeout;
  final DateTime Function() _now;
  final McpTransportFactory _transportFactory;

  final Map<String, _PoolSession> _sessions = {};
  final Map<String, _PoolEntry> _entries = {};
  final Map<String, McpOAuth> _oauthByStore = {};
  bool _closed = false;

  bool get isClosed => _closed;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Classifies [server] and computes its canonical [McpPoolKey].
  static McpPoolKey classifyKey(
    McpServer server, {
    required Map<String, String> environment,
    required Map<String, String> commandEnvironment,
    required String cwd,
    required String sessionKey,
  }) {
    final normalizedCwd = _normalizeCwd(cwd);
    final scope = classifyScope(server, environment: environment);
    final fingerprint = computeFingerprint(
      server,
      environment: environment,
      commandEnvironment: commandEnvironment,
      cwd: normalizedCwd,
      includeCwd: scope != McpPoolScope.global,
    );
    return McpPoolKey(
      fingerprint: fingerprint,
      scope: scope,
      cwd: scope == McpPoolScope.project ? normalizedCwd : null,
      sessionKey: scope == McpPoolScope.isolated ? sessionKey : null,
    );
  }

  /// Determines whether [server] can be shared globally, per project `cwd`,
  /// or must stay isolated per session.
  static McpPoolScope classifyScope(
    McpServer server, {
    Map<String, String> environment = const {},
  }) {
    final config = server.config;
    if (config['isolated'] == true ||
        config['shared'] == false ||
        config['pool'] == false ||
        _referencesSessionEnv(config)) {
      return McpPoolScope.isolated;
    }
    if (server.scope == 'project' || server.scope == 'local') {
      return McpPoolScope.project;
    }
    if (_referencesWorkspaceOrRelativePath(config, environment)) {
      return McpPoolScope.project;
    }
    return McpPoolScope.global;
  }

  /// Computes a deterministic SHA-256 hex digest of [server]'s normalized
  /// configuration. Any change to command, args, env, type, URL, headers,
  /// proxy/runtime environment, or (for project-scoped servers) `cwd` produces
  /// a distinct fingerprint and invalidates both pooling and schema cache.
  static String computeFingerprint(
    McpServer server, {
    required Map<String, String> environment,
    required Map<String, String> commandEnvironment,
    required String cwd,
    required bool includeCwd,
  }) {
    final config = server.config;
    final expandedEnv = <String, String>{};
    final rawEnv = asMap(config['env']);
    final envKeys = rawEnv.keys.toList()..sort();
    for (final key in envKeys) {
      final value = rawEnv[key];
      if (value != null) {
        expandedEnv[key] = _expandWithWorkspace('$value', environment, cwd);
      }
    }

    final runtimeEnv = <String, String>{};
    final runtimeKeys = [
      for (final key in commandEnvironment.keys)
        if (!_isVolatileEnvKey(key)) key,
    ]..sort();
    for (final key in runtimeKeys) {
      runtimeEnv[key] = commandEnvironment[key]!;
    }

    final Map<String, Object?> canonical;
    if (server.type == 'http' ||
        server.type == 'streamable-http' ||
        server.type == 'sse') {
      final rawHeaders = asMap(config['headers']);
      final headerKeys = rawHeaders.keys.toList()..sort();
      final headers = <String, String>{
        for (final key in headerKeys)
          if (rawHeaders[key] != null)
            key: _expandWithWorkspace('${rawHeaders[key]}', environment, cwd),
      };
      canonical = {
        'v': 2,
        'type': server.type,
        'url': _expandWithWorkspace(
          asString(config['url']) ?? '',
          environment,
          cwd,
        ),
        'headers': headers,
        'runtimeEnv': runtimeEnv,
        if (includeCwd) 'cwd': _normalizeCwd(cwd),
      };
    } else {
      final rawCommand = asString(config['command']) ?? '';
      final command = _expandWithWorkspace(rawCommand, environment, cwd);
      final args = [
        for (final arg in asList(config['args']))
          _expandWithWorkspace('$arg', environment, cwd),
      ];
      final rawCwd = asText(config['cwd']);
      final String? explicitCwd;
      if (rawCwd == null) {
        explicitCwd = includeCwd ? _normalizeCwd(cwd) : null;
      } else {
        final expanded = _expandWithWorkspace(rawCwd, environment, cwd);
        explicitCwd = _normalizeCwd(
          p.isAbsolute(expanded) ? expanded : p.join(cwd, expanded),
        );
      }
      canonical = {
        'v': 2,
        'type': 'stdio',
        'command': command,
        'args': args,
        'env': expandedEnv,
        'runtimeEnv': runtimeEnv,
        'cwd': ?explicitCwd,
      };
    }
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }

  /// Registers [registration] and returns its normalized server bindings.
  ///
  /// Spawns **zero** child processes.
  List<String> registerSession(McpSessionRegistration registration) {
    if (_closed) {
      throw StateError('MCP pool is closed');
    }
    if (_sessions.containsKey(registration.sessionKey)) {
      unawaited(unregisterSession(registration.sessionKey));
    }
    final normalizedCwd = _normalizeCwd(registration.cwd);
    final roots = List<String>.unmodifiable(
      registration.roots.isEmpty ? [normalizedCwd] : registration.roots,
    );
    final bindings = <String, _SessionServerBinding>{};
    final serverNames = <String>[];

    for (final MapEntry(:key, :value) in registration.servers.entries) {
      if (value.type == 'sdk') continue;
      final poolKey = classifyKey(
        value,
        environment: registration.environment,
        commandEnvironment: registration.commandEnvironment,
        cwd: normalizedCwd,
        sessionKey: registration.sessionKey,
      );
      final isShared = poolKey.scope != McpPoolScope.isolated;
      final entryEnv = isShared
          ? _stripVolatileEnv(registration.environment)
          : Map<String, String>.unmodifiable(registration.environment);
      final entryCmdEnv = isShared
          ? _stripVolatileEnv(registration.commandEnvironment)
          : Map<String, String>.unmodifiable(registration.commandEnvironment);
      final entry = _entries.putIfAbsent(
        poolKey.id,
        () => _PoolEntry(
          key: poolKey,
          templateServer: McpServer(
            name: value.name,
            scope: value.scope,
            config: Map<String, Object?>.of(value.config),
          ),
          cwd: normalizedCwd,
          environment: entryEnv,
          commandEnvironment: entryCmdEnv,
          oauth: _oauthFor(
            registration.oauthStoreFile,
            registration.environment,
          ),
        ),
      );
      entry.sessions.add(registration.sessionKey);
      entry.sessionRoots[registration.sessionKey] = roots;
      bindings[key] = _SessionServerBinding(
        name: key,
        scope: value.scope,
        originalType: value.type,
        config: Map<String, Object?>.of(value.config),
        entry: entry,
      );
      serverNames.add(key);
    }

    _sessions[registration.sessionKey] = _PoolSession(
      sessionKey: registration.sessionKey,
      cwd: normalizedCwd,
      roots: roots,
      bindings: bindings,
      projectDisabledServers: Set<String>.of(
        registration.projectDisabledServers,
      ),
      disabledServers: Set<String>.of(registration.disabledServers),
      disabledTools: _copyToolSets(registration.disabledTools),
      deniedRules: Set<String>.of(registration.deniedRules),
    );
    return serverNames;
  }

  /// Whether [sessionKey] is currently registered and active.
  bool hasSession(String sessionKey) =>
      !_closed && _sessions.containsKey(sessionKey);

  /// Whether [serverName] is registered under [sessionKey].
  bool hasSessionServer(String sessionKey, String serverName) =>
      !_closed &&
      (_sessions[sessionKey]?.bindings.containsKey(serverName) ?? false);

  /// Server names registered for [sessionKey] that are not currently disabled.
  List<String> enabledServerNames(String sessionKey) {
    final session = _sessions[sessionKey];
    if (session == null) return const [];
    return [
      for (final name in session.bindings.keys)
        if (!session.isServerDisabled(name)) name,
    ];
  }

  /// Updates dynamic server/tool disable filters for [sessionKey].
  void updateSessionFilters(
    String sessionKey, {
    Set<String>? projectDisabledServers,
    Set<String>? disabledServers,
    Map<String, Set<String>>? disabledTools,
    Set<String>? deniedRules,
  }) {
    final session = _sessions[sessionKey];
    if (session == null) return;
    if (projectDisabledServers != null) {
      session.projectDisabledServers = Set<String>.of(projectDisabledServers);
    }
    if (disabledServers != null) {
      session.disabledServers = Set<String>.of(disabledServers);
    }
    if (disabledTools != null) {
      session.disabledTools = _copyToolSets(disabledTools);
    }
    if (deniedRules != null) {
      session.deniedRules = Set<String>.of(deniedRules);
    }
    for (final binding in session.bindings.values) {
      if (binding.entry.key.scope == McpPoolScope.isolated &&
          session.isServerDisabled(binding.name)) {
        unawaited(_disconnectUpstream(binding.entry));
      }
    }
  }

  /// Toggles whether [serverName] is disabled in this session's project
  /// (`~/.claude.json` `projects[cwd].disabledMcpServers`) without altering
  /// Customize/policy `disabledServers` or `deniedRules`.
  void setProjectServerEnabled(
    String sessionKey,
    String serverName,
    bool enabled,
  ) {
    final session = _sessions[sessionKey];
    if (session == null) return;
    if (enabled) {
      session.projectDisabledServers.remove(serverName);
    } else {
      session.projectDisabledServers.add(serverName);
      final binding = session.bindings[serverName];
      if (binding != null && binding.entry.key.scope == McpPoolScope.isolated) {
        unawaited(_disconnectUpstream(binding.entry));
      }
    }
  }

  /// Revokes [sessionKey] immediately, decrements pool refCounts, tears down
  /// any session-isolated upstreams immediately, and ensures shared upstreams
  /// have their idle teardown timer armed.
  Future<void> unregisterSession(String sessionKey) async {
    final session = _sessions.remove(sessionKey);
    if (session == null) return;
    final teardowns = <Future<void>>[];
    for (final binding in session.bindings.values) {
      final entry = binding.entry;
      entry.sessions.remove(sessionKey);
      entry.sessionRoots.remove(sessionKey);
      if (entry.key.scope == McpPoolScope.isolated) {
        _entries.remove(entry.key.id);
        teardowns.add(_disconnectUpstream(entry));
      } else if (entry.sessions.isEmpty) {
        if (entry.isLive && entry.inFlightCalls == 0) {
          _armIdleTimer(entry);
        } else {
          _pruneEntryIfUnused(entry);
        }
      }
    }
    if (teardowns.isNotEmpty) {
      await Future.wait(teardowns);
    }
  }

  /// Invalidates the cached schema for [serverName] in [sessionKey], tears
  /// down its pooled upstream (if live), and forces a cold reconnect + schema
  /// refresh.
  Future<void> reconnect(String sessionKey, String serverName) async {
    final session = _sessions[sessionKey];
    if (session == null) {
      throw JsonRpcError('Unknown MCP session', code: -32000);
    }
    final binding = session.bindings[serverName];
    if (binding == null) {
      throw JsonRpcError('Unknown MCP server "$serverName"', code: -32000);
    }
    if (session.isServerDisabled(serverName)) {
      throw JsonRpcError('MCP server "$serverName" is disabled', code: -32000);
    }
    final entry = binding.entry;
    schemaCache.invalidate(entry.key.fingerprint);
    await _disconnectUpstream(entry);
    await _ensureProbed(entry, sessionKey: sessionKey, forceProbe: true);
  }

  /// Handles a single JSON-RPC 2.0 message scoped to ([sessionKey],
  /// [serverName]). Returns `null` for notifications.
  Future<Map<String, Object?>?> handleMessage(
    String sessionKey,
    String serverName,
    Map<String, Object?> message, {
    bool forceReconnect = false,
  }) async {
    final id = message['id'];
    final hasId = id != null;
    if (_closed) {
      return hasId ? _errorResponse(id, -32000, 'MCP hub is closed') : null;
    }
    final session = _sessions[sessionKey];
    if (session == null) {
      return hasId ? _errorResponse(id, -32000, 'Unknown MCP session') : null;
    }
    final binding = session.bindings[serverName];
    if (binding == null) {
      return hasId
          ? _errorResponse(id, -32000, 'Unknown MCP server "$serverName"')
          : null;
    }
    if (session.isServerDisabled(serverName)) {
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
    final entry = binding.entry;

    if (method == 'tools/call') {
      final toolName = asString(params['name']);
      if (toolName != null && session.isToolDisabled(serverName, toolName)) {
        return hasId
            ? _errorResponse(
                id,
                -32000,
                'MCP tool "$toolName" on server "$serverName" is disabled',
              )
            : null;
      }
    }

    // `notifications/initialized` never needs to spawn an upstream process.
    if (!hasId && method == 'notifications/initialized') {
      return null;
    }

    // Explicit reconnect requested on initialize (e.g. UI "Reconnect" button
    // or `/mcp reconnect`): invalidate cache and cold-probe fresh upstream.
    if (forceReconnect && method == 'initialize') {
      try {
        await reconnect(sessionKey, serverName);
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
    }

    // Discovery methods (`initialize`, `tools/list`, `resources/list`,
    // `prompts/list` without pagination cursor) serve directly from persistent
    // schema cache with ZERO subprocesses spawned when warm.
    if (method == 'initialize') {
      if (!hasId) return null;
      if (entry.isLive && entry.initResult != null) {
        return {'jsonrpc': '2.0', 'id': id, 'result': entry.initResult};
      }
      final cached = schemaCache.get(entry.key.fingerprint);
      if (cached != null) {
        return {'jsonrpc': '2.0', 'id': id, 'result': cached.initResult};
      }
      try {
        final schema = await _ensureProbed(
          entry,
          sessionKey: sessionKey,
          clientInitParams: params,
        );
        return {'jsonrpc': '2.0', 'id': id, 'result': schema.initResult};
      } on McpUnauthorized {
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

    final hasCursor = asString(params['cursor']) != null;
    if (!hasCursor &&
        (method == 'tools/list' ||
            method == 'resources/list' ||
            method == 'prompts/list')) {
      if (!hasId) return null;
      if (!entry.isLive) {
        final cached = schemaCache.get(entry.key.fingerprint);
        if (cached != null) {
          return _discoveryReply(
            id,
            method,
            cached,
            session: session,
            serverName: serverName,
          );
        }
        try {
          final schema = await _ensureProbed(entry, sessionKey: sessionKey);
          return _discoveryReply(
            id,
            method,
            schema,
            session: session,
            serverName: serverName,
          );
        } on McpUnauthorized {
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
    }

    // Real execution (`tools/call`, `resources/read`, `prompts/get`, live
    // paginated list, or other RPC): lazily start or reuse pooled upstream.
    // Hold `inFlightCalls` BEFORE awaiting `_ensureConnected` so the idle
    // teardown timer cannot race and disconnect the upstream in the await gap.
    entry.inFlightCalls++;
    entry.cancelIdleTimer();
    try {
      final JsonRpcPeer peer;
      try {
        peer = await _ensureConnected(entry, sessionKey: sessionKey);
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

      if (_closed || !_sessions.containsKey(sessionKey)) {
        return hasId ? _errorResponse(id, -32000, 'MCP session closed') : null;
      }
      if (session.isServerDisabled(serverName)) {
        return hasId
            ? _errorResponse(id, -32000, 'MCP server "$serverName" is disabled')
            : null;
      }
      if (method == 'tools/call') {
        final toolName = asString(params['name']);
        if (toolName != null && session.isToolDisabled(serverName, toolName)) {
          return hasId
              ? _errorResponse(
                  id,
                  -32000,
                  'MCP tool "$toolName" on server "$serverName" is disabled',
                )
              : null;
        }
      }

      if (!hasId) {
        await peer.notify(method, hasParams ? params : null).catchError((_) {});
        return null;
      }

      if (entry.key.scope == McpPoolScope.isolated) {
        entry.activeRoots = session.roots;
      }
      final timeout = method == 'tools/call' ? toolTimeout : connectTimeout;
      try {
        final result = await peer.request(
          method,
          hasParams ? params : null,
          timeout,
        );
        if (method == 'tools/list') {
          final rawTools = result['tools'];
          if (rawTools is List && !hasCursor) {
            final parsed = [for (final item in rawTools) asMap(item)];
            _updateCachedList(entry, tools: parsed);
            return {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                ...result,
                'tools': _filterTools(session, serverName, parsed),
              },
            };
          }
          if (rawTools is List) {
            final parsed = [for (final item in rawTools) asMap(item)];
            return {
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                ...result,
                'tools': _filterTools(session, serverName, parsed),
              },
            };
          }
        } else if (method == 'resources/list' && !hasCursor) {
          final raw = result['resources'];
          if (raw is List) {
            _updateCachedList(
              entry,
              resources: [for (final item in raw) asMap(item)],
            );
          }
        } else if (method == 'prompts/list' && !hasCursor) {
          final raw = result['prompts'];
          if (raw is List) {
            _updateCachedList(
              entry,
              prompts: [for (final item in raw) asMap(item)],
            );
          }
        }
        return {'jsonrpc': '2.0', 'id': id, 'result': result};
      } on McpUnauthorized {
        entry.lastStatus = 'needs-auth';
        entry.lastError = null;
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
    } finally {
      entry.inFlightCalls--;
      entry.lastActivity = _now().toUtc();
      if (entry.inFlightCalls <= 0) {
        entry.inFlightCalls = 0;
        if (entry.key.scope == McpPoolScope.isolated &&
            !_sessions.containsKey(sessionKey)) {
          unawaited(_disconnectUpstream(entry));
        } else if (entry.isLive && !_closed) {
          _armIdleTimer(entry);
        } else {
          _pruneEntryIfUnused(entry);
        }
      }
    }
  }

  /// Returns `mcp_status`-compatible status entries for [sessionKey] without
  /// spawning any upstream process.
  List<Map<String, Object?>> statuses(String sessionKey) {
    final session = _sessions[sessionKey];
    if (session == null) return const [];
    return [
      for (final binding in session.bindings.values)
        _statusOf(session, binding),
    ];
  }

  /// Current pool statistics for observability and tests.
  McpPoolStats stats() => McpPoolStats(
    sessionCount: _sessions.length,
    poolEntryCount: _entries.length,
    liveUpstreamCount: _entries.values.where((e) => e.isLive).length,
    cachedSchemaCount: schemaCache.length,
  );

  /// Closes every pooled upstream transport and prevents further registrations
  /// or RPCs.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final entries = List<_PoolEntry>.of(_entries.values);
    _sessions.clear();
    _entries.clear();
    await Future.wait([
      for (final entry in entries) _disconnectUpstream(entry),
    ]);
  }

  // --- Internal pooling, schema probing, and idle teardown -------------------

  Map<String, Object?> _statusOf(
    _PoolSession session,
    _SessionServerBinding binding,
  ) {
    final entry = binding.entry;
    final cached = schemaCache.get(entry.key.fingerprint);
    final disabled = session.isServerDisabled(binding.name);
    final status = disabled
        ? 'disabled'
        : entry.isLive
        ? 'connected'
        : cached != null
        ? 'connected'
        : entry.lastStatus;
    final serverInfo = entry.isLive
        ? asMap(entry.initResult?['serverInfo'])
        : asMap(cached?.initResult['serverInfo']);
    final tools = cached?.tools ?? entry.lastTools;
    final safeUrl = _redactedUrl(asString(binding.config['url']));
    return {
      'name': binding.name,
      'status': status,
      'scope': binding.scope,
      if (serverInfo.isNotEmpty)
        'serverInfo': {
          'name': serverInfo['name'],
          'version': serverInfo['version'],
        },
      'tools': [
        for (final tool in tools)
          if (asString(tool['name']) case final toolName?
              when !session.isToolDisabled(binding.name, toolName))
            {
              'name': toolName,
              if (tool['annotations'] != null)
                'annotations': tool['annotations'],
            },
      ],
      if (!disabled && entry.lastError != null) 'error': entry.lastError,
      'config': {
        'type': binding.originalType,
        if (binding.originalType != 'stdio' && safeUrl != null) 'url': safeUrl,
      },
    };
  }

  Map<String, Object?> _discoveryReply(
    Object id,
    String method,
    McpCachedSchema schema, {
    required _PoolSession session,
    required String serverName,
  }) => switch (method) {
    'tools/list' => {
      'jsonrpc': '2.0',
      'id': id,
      'result': {'tools': _filterTools(session, serverName, schema.tools)},
    },
    'resources/list' => {
      'jsonrpc': '2.0',
      'id': id,
      'result': {'resources': schema.resources},
    },
    'prompts/list' => {
      'jsonrpc': '2.0',
      'id': id,
      'result': {'prompts': schema.prompts},
    },
    _ => {'jsonrpc': '2.0', 'id': id, 'result': const <String, Object?>{}},
  };

  List<Map<String, Object?>> _filterTools(
    _PoolSession session,
    String serverName,
    List<Map<String, Object?>> tools,
  ) => [
    for (final tool in tools)
      if (asString(tool['name']) case final toolName?
          when !session.isToolDisabled(serverName, toolName))
        tool
      else if (asString(tool['name']) == null)
        tool,
  ];

  Future<McpCachedSchema> _ensureProbed(
    _PoolEntry entry, {
    required String sessionKey,
    Map<String, Object?>? clientInitParams,
    bool forceProbe = false,
  }) {
    if (!forceProbe) {
      final cached = schemaCache.get(entry.key.fingerprint);
      if (cached != null) return Future.value(cached);
      if (entry.probing case final inFlight?) return inFlight;
    }
    Future<McpCachedSchema>? created;
    final run =
        _probe(
          entry,
          sessionKey: sessionKey,
          clientInitParams: clientInitParams,
        ).whenComplete(() {
          if (identical(entry.probing, created)) {
            entry.probing = null;
          }
        });
    created = run;
    return entry.probing = run;
  }

  Future<McpCachedSchema> _probe(
    _PoolEntry entry, {
    required String sessionKey,
    Map<String, Object?>? clientInitParams,
  }) async {
    entry.inFlightCalls++;
    entry.cancelIdleTimer();
    try {
      final peer = await _ensureConnected(
        entry,
        sessionKey: sessionKey,
        clientInitParams: clientInitParams,
      );
      final initResult = entry.initResult ?? const <String, Object?>{};
      final caps = asMap(initResult['capabilities']);
      Future<List<Map<String, Object?>>> listAll(
        String method,
        String key,
      ) async {
        final out = <Map<String, Object?>>[];
        String? cursor;
        for (var page = 0; page < 20; page++) {
          final res = await peer.request(method, {
            'cursor': ?cursor,
          }, connectTimeout);
          final items = res[key];
          if (items is! List<Object?>) break;
          out.addAll(items.map(asMap));
          cursor = asString(res['nextCursor']);
          if (cursor == null) break;
        }
        return out;
      }

      List<Map<String, Object?>> tools = const [];
      if (caps.containsKey('tools') || caps.isEmpty) {
        try {
          tools = await listAll('tools/list', 'tools');
        } on McpUnauthorized {
          rethrow;
        } on Object {
          tools = const [];
        }
      }
      final resources = caps.containsKey('resources')
          ? await listAll(
              'resources/list',
              'resources',
            ).catchError((_) => <Map<String, Object?>>[])
          : const <Map<String, Object?>>[];
      final prompts = caps.containsKey('prompts')
          ? await listAll(
              'prompts/list',
              'prompts',
            ).catchError((_) => <Map<String, Object?>>[])
          : const <Map<String, Object?>>[];

      final schema = McpCachedSchema(
        fingerprint: entry.key.fingerprint,
        cachedAt: _now().toUtc(),
        initResult: initResult,
        tools: tools,
        resources: resources,
        prompts: prompts,
      );
      entry.lastTools = tools;
      schemaCache.put(schema);
      return schema;
    } finally {
      entry.inFlightCalls--;
      entry.lastActivity = _now().toUtc();
      if (entry.inFlightCalls <= 0) {
        entry.inFlightCalls = 0;
        if (entry.isLive && !_closed) {
          _armIdleTimer(entry);
        } else {
          _pruneEntryIfUnused(entry);
        }
      }
    }
  }

  Future<JsonRpcPeer> _ensureConnected(
    _PoolEntry entry, {
    required String sessionKey,
    Map<String, Object?>? clientInitParams,
  }) {
    if (_closed) {
      return Future.error(
        const JsonRpcError('MCP hub is closed', code: -32000),
      );
    }
    if (entry.connecting case final inFlight?) return inFlight;
    if (entry.peer case final peer?
        when !peer.closed && entry.initResult != null) {
      return Future.value(peer);
    }
    final expectedGeneration = entry.connectGeneration;
    Future<JsonRpcPeer>? created;
    final run =
        _connectUpstream(
          entry,
          expectedGeneration: expectedGeneration,
          sessionKey: sessionKey,
          clientInitParams: clientInitParams,
        ).whenComplete(() {
          if (identical(entry.connecting, created)) {
            entry.connecting = null;
          }
          _pruneEntryIfUnused(entry);
        });
    created = run;
    return entry.connecting = run;
  }

  Future<JsonRpcPeer> _connectUpstream(
    _PoolEntry entry, {
    required int expectedGeneration,
    required String sessionKey,
    Map<String, Object?>? clientInitParams,
  }) async {
    if (entry.transport != null || entry.peer != null) {
      await _disconnectUpstream(entry, invalidateConnecting: false);
    }
    if (entry.disconnecting case final pendingDisconnect?) {
      await pendingDisconnect.catchError((Object _) {});
    }
    if (_closed || entry.connectGeneration != expectedGeneration) {
      throw const JsonRpcError('MCP connection superseded', code: -32000);
    }
    await _evictIdleUpstreamsIfNeeded(excluding: entry);
    _tightenIdleTimersIfPressured();
    if (_closed || entry.connectGeneration != expectedGeneration) {
      throw const JsonRpcError('MCP connection superseded', code: -32000);
    }
    entry.lastStatus = 'pending';
    entry.lastError = null;
    if (entry.key.scope == McpPoolScope.isolated) {
      entry.activeRoots = _sessions[sessionKey]?.roots ?? [entry.cwd];
    } else {
      entry.activeRoots = const [];
    }
    McpTransport? transport;
    JsonRpcPeer? peer;
    try {
      final server = McpServer(
        name: entry.templateServer.name,
        scope: entry.templateServer.scope,
        config: _expandedServerConfig(entry),
      );
      transport = entry.transport = _transportFactory(
        server,
        environment: entry.environment,
        commandEnvironment: entry.commandEnvironment,
        cwd: entry.cwd,
        oauth: entry.oauth,
      );
      final activeTransport = transport;
      peer = entry.peer = JsonRpcPeer(
        activeTransport.send,
        onRequest: (method, params) =>
            _handleUpstreamRequest(entry, method, params),
        onNotification: (method, params) =>
            _handleUpstreamNotification(entry, method),
      );
      final activePeer = peer;
      entry.subscription = activeTransport.messages.listen(
        activePeer.receive,
        onError: (Object error) {
          if (!identical(entry.peer, activePeer)) return;
          activePeer.close(_sanitizeText(entry, '$error'));
        },
        onDone: () {
          if (!identical(entry.peer, activePeer)) return;
          activePeer.close('the server closed the connection');
          entry.cancelIdleTimer();
          entry
            ..peer = null
            ..transport = null
            ..subscription = null
            ..initResult = null;
          if (!_closed && entry.lastStatus == 'connected') {
            entry.lastStatus = 'failed';
            entry.lastError = _sanitizeText(
              entry,
              activeTransport.detail ?? 'The connection closed',
            );
          }
          _pruneEntryIfUnused(entry);
        },
      );

      await activeTransport.start().timeout(
        connectTimeout,
        onTimeout: () => throw JsonRpcTimeout('start', connectTimeout),
      );
      if (_closed ||
          entry.connectGeneration != expectedGeneration ||
          !identical(entry.peer, activePeer)) {
        activePeer.close('closed');
        if (identical(entry.peer, activePeer) ||
            identical(entry.transport, activeTransport)) {
          await _disconnectUpstream(entry, invalidateConnecting: false);
        } else {
          await activeTransport.close().catchError((Object _) {});
        }
        throw const JsonRpcError('MCP connection superseded', code: -32000);
      }

      final protocolVersion =
          asString(clientInitParams?['protocolVersion']) ?? mcpProtocolVersion;
      final clientInfo = asMap(clientInitParams?['clientInfo']);
      final supportsRoots = entry.key.scope != McpPoolScope.global;
      final init = await activePeer.request('initialize', {
        'protocolVersion': protocolVersion,
        'capabilities': {
          if (supportsRoots) 'roots': {'listChanged': false},
        },
        'clientInfo': clientInfo.isNotEmpty
            ? clientInfo
            : const {'name': 'baocode-mcp-hub', 'version': '1.0.0'},
      }, connectTimeout);
      if (_closed ||
          entry.connectGeneration != expectedGeneration ||
          !identical(entry.peer, activePeer)) {
        activePeer.close('closed');
        if (identical(entry.peer, activePeer) ||
            identical(entry.transport, activeTransport)) {
          await _disconnectUpstream(entry, invalidateConnecting: false);
        } else {
          await activeTransport.close().catchError((Object _) {});
        }
        throw const JsonRpcError('MCP connection superseded', code: -32000);
      }
      if (activeTransport case final StreamableHttpTransport http) {
        http.protocolVersion =
            asString(init['protocolVersion']) ?? mcpProtocolVersion;
      }
      entry.initResult = init;
      entry.lastStatus = 'connected';
      entry.lastError = null;
      entry.lastActivity = _now().toUtc();
      await activePeer.notify('notifications/initialized').catchError((_) {});
      _tightenIdleTimersIfPressured();
      if (entry.inFlightCalls == 0 && !_closed) {
        _armIdleTimer(entry);
      }
      return activePeer;
    } on McpUnauthorized {
      final current =
          entry.connectGeneration == expectedGeneration &&
          identical(entry.peer, peer);
      if (current) {
        entry.lastStatus = 'needs-auth';
        entry.lastError = null;
        await _disconnectUpstream(entry, invalidateConnecting: false);
      } else {
        peer?.close('superseded');
        await transport?.close().catchError((Object _) {});
      }
      rethrow;
    } on Object catch (error) {
      final current =
          entry.connectGeneration == expectedGeneration &&
          identical(entry.peer, peer);
      if (current) {
        final detail = transport?.detail;
        final raw = detail == null || detail.isEmpty
            ? '$error'
            : '$error\n$detail';
        entry.lastStatus = 'failed';
        entry.lastError = _sanitizeText(entry, raw);
        await _disconnectUpstream(entry, invalidateConnecting: false);
      } else {
        peer?.close('superseded');
        await transport?.close().catchError((Object _) {});
      }
      rethrow;
    }
  }

  Future<Object?> _handleUpstreamRequest(
    _PoolEntry entry,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'ping':
        return const <String, Object?>{};
      case 'roots/list':
        if (entry.key.scope == McpPoolScope.global) {
          throw JsonRpcError('Method not found: $method', code: -32601);
        }
        final roots = entry.key.scope == McpPoolScope.isolated
            ? (entry.activeRoots.isNotEmpty ? entry.activeRoots : [entry.cwd])
            : [entry.cwd];
        return {
          'roots': [
            for (final dir in roots)
              {'uri': Uri.directory(dir).toString(), 'name': p.basename(dir)},
          ],
        };
      default:
        throw JsonRpcError('Method not found: $method', code: -32601);
    }
  }

  void _handleUpstreamNotification(_PoolEntry entry, String method) {
    if (_closed || !entry.isLive) return;
    if (method == 'notifications/tools/list_changed' ||
        method == 'notifications/resources/list_changed' ||
        method == 'notifications/prompts/list_changed') {
      schemaCache.invalidate(entry.key.fingerprint);
      final sessionKey = entry.sessions.firstOrNull ?? '';
      unawaited(
        _ensureProbed(
          entry,
          sessionKey: sessionKey,
          forceProbe: true,
        ).catchError(
          (_) => McpCachedSchema(
            fingerprint: entry.key.fingerprint,
            cachedAt: _now().toUtc(),
            initResult: entry.initResult ?? const {},
          ),
        ),
      );
    }
  }

  void _updateCachedList(
    _PoolEntry entry, {
    List<Map<String, Object?>>? tools,
    List<Map<String, Object?>>? resources,
    List<Map<String, Object?>>? prompts,
  }) {
    if (tools != null) entry.lastTools = tools;
    final existing = schemaCache.get(entry.key.fingerprint);
    final initResult = entry.initResult ?? existing?.initResult;
    if (initResult == null) return;
    schemaCache.put(
      McpCachedSchema(
        fingerprint: entry.key.fingerprint,
        cachedAt: _now().toUtc(),
        initResult: initResult,
        tools: tools ?? existing?.tools ?? const [],
        resources: resources ?? existing?.resources ?? const [],
        prompts: prompts ?? existing?.prompts ?? const [],
      ),
    );
  }

  void _pruneEntryIfUnused(_PoolEntry entry) {
    if (!_closed &&
        entry.sessions.isEmpty &&
        !entry.isLive &&
        entry.connecting == null &&
        entry.inFlightCalls == 0 &&
        identical(_entries[entry.key.id], entry)) {
      _entries.remove(entry.key.id);
    }
  }

  int get _liveOrConnectingCount => _entries.values
      .where((e) => e.isLive || e.connecting != null || e.transport != null)
      .length;

  /// When the pool hits [maxUpstreams], evicts the least-recently-used idle
  /// upstream(s) before spawning another process. Never interrupts an upstream
  /// with active tool calls or an in-flight connection/probe.
  Future<void> _evictIdleUpstreamsIfNeeded({
    required _PoolEntry excluding,
  }) async {
    final otherActive = _entries.values
        .where(
          (e) =>
              !identical(e, excluding) &&
              (e.isLive || e.connecting != null || e.transport != null),
        )
        .length;
    final excess = otherActive + 1 - maxUpstreams;
    if (excess <= 0) return;
    final candidates =
        [
          for (final candidate in _entries.values)
            if (!identical(candidate, excluding) &&
                candidate.isLive &&
                candidate.inFlightCalls == 0 &&
                candidate.connecting == null &&
                candidate.probing == null)
              candidate,
        ]..sort((a, b) {
          final ta = a.lastActivity ?? DateTime.fromMillisecondsSinceEpoch(0);
          final tb = b.lastActivity ?? DateTime.fromMillisecondsSinceEpoch(0);
          return ta.compareTo(tb);
        });
    final toEvict = candidates.take(excess).toList();
    if (toEvict.isEmpty) return;
    await Future.wait([
      for (final candidate in toEvict)
        _disconnectUpstream(candidate).whenComplete(() {
          _pruneEntryIfUnused(candidate);
        }),
    ]);
  }

  int get _highWaterCount => (maxUpstreams * 3 + 3) ~/ 4;

  Duration get _effectivePressuredTimeout =>
      pressuredIdleTimeout < idleTimeout ? pressuredIdleTimeout : idleTimeout;

  /// When pool occupancy reaches the high-water mark, reschedules any existing
  /// idle timers sleeping under [idleTimeout] down to the remaining
  /// [pressuredIdleTimeout] (disconnecting immediately if already past due).
  void _tightenIdleTimersIfPressured() {
    if (_closed || _liveOrConnectingCount < _highWaterCount) return;
    final cap = _effectivePressuredTimeout;
    final now = _now().toUtc();
    for (final candidate in List<_PoolEntry>.of(_entries.values)) {
      if (!candidate.isLive ||
          candidate.inFlightCalls > 0 ||
          candidate.connecting != null ||
          candidate.idleTimer == null) {
        continue;
      }
      final last = candidate.lastActivity ?? now;
      final elapsed = now.difference(last);
      final remaining = elapsed.isNegative ? cap : cap - elapsed;
      final newDeadline = remaining <= Duration.zero ? now : now.add(remaining);
      final existingDeadline = candidate.idleTimerDeadline;
      if (existingDeadline != null && !newDeadline.isBefore(existingDeadline)) {
        continue;
      }
      if (remaining <= Duration.zero) {
        candidate.cancelIdleTimer();
        unawaited(
          _disconnectUpstream(candidate).whenComplete(() {
            _pruneEntryIfUnused(candidate);
          }),
        );
      } else {
        _scheduleIdleTimer(candidate, remaining, deadline: newDeadline);
      }
    }
  }

  void _armIdleTimer(_PoolEntry entry) {
    entry.cancelIdleTimer();
    if (_closed || !entry.isLive || entry.inFlightCalls > 0) return;
    final pressured = _liveOrConnectingCount >= _highWaterCount;
    final delay = pressured ? _effectivePressuredTimeout : idleTimeout;
    _scheduleIdleTimer(entry, delay, deadline: _now().toUtc().add(delay));
  }

  void _scheduleIdleTimer(
    _PoolEntry entry,
    Duration delay, {
    required DateTime deadline,
  }) {
    entry.cancelIdleTimer();
    entry.idleTimerDeadline = deadline;
    entry.idleTimer = Timer(delay, () {
      entry.idleTimer = null;
      entry.idleTimerDeadline = null;
      if (_closed ||
          !entry.isLive ||
          entry.inFlightCalls > 0 ||
          entry.connecting != null) {
        return;
      }
      unawaited(
        _disconnectUpstream(entry).whenComplete(() {
          _pruneEntryIfUnused(entry);
        }),
      );
    });
  }

  Future<void> _disconnectUpstream(
    _PoolEntry entry, {
    bool invalidateConnecting = true,
  }) {
    if (invalidateConnecting) {
      entry.connectGeneration++;
      entry.connecting = null;
      entry.probing = null;
    }
    entry.cancelIdleTimer();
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
    final previous = entry.disconnecting;
    if (transport == null && previous == null) {
      return Future.value();
    }
    late final Future<void> run;
    run =
        () async {
          if (previous != null) {
            await previous.catchError((Object _) {});
          }
          if (transport != null) {
            try {
              await transport.close().timeout(
                const Duration(seconds: 8),
                onTimeout: () {},
              );
            } on Object {
              // Already exited.
            }
          }
        }().whenComplete(() {
          if (identical(entry.disconnecting, run)) {
            entry.disconnecting = null;
          }
        });
    return entry.disconnecting = run;
  }

  McpOAuth? _oauthFor(String? storeFile, Map<String, String> environment) {
    if (storeFile == null || storeFile.isEmpty) return null;
    return _oauthByStore.putIfAbsent(
      storeFile,
      () => McpOAuth(storeFile: storeFile, environment: environment),
    );
  }

  Map<String, Object?> _expandedServerConfig(_PoolEntry entry) {
    final raw = entry.templateServer.config;
    if (!_referencesWorkspacePlaceholder(raw)) return raw;
    return _replaceWorkspacePlaceholders(raw, entry.cwd);
  }

  List<String> _secretValues(_PoolEntry entry) {
    final cached = entry.secrets;
    if (cached != null) return cached;
    final values = <String>{};
    void collect(Object? map) {
      for (final value in asMap(map).values) {
        if (value == null) continue;
        final raw = '$value';
        final expanded = McpManager.expandEnv(raw, entry.environment);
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

    collect(entry.templateServer.config['env']);
    collect(entry.templateServer.config['headers']);
    final url = entry.templateServer.urlIn(entry.environment);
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

  String _sanitizeText(_PoolEntry entry, String text) {
    var out = text;
    for (final secret in _secretValues(entry)) {
      if (out.contains(secret)) {
        out = out.replaceAll(secret, '[REDACTED]');
      }
    }
    return out
        .replaceAllMapped(
          RegExp(r'(Bearer|Basic)\s+\S+', caseSensitive: false),
          (m) => '${m[1]} [REDACTED]',
        )
        .replaceAll(RegExp(r'://[^/\s@]+@'), '://[REDACTED]@')
        .replaceAllMapped(
          RegExp(r'(authorization\s*[:=]\s*)[^\r\n,;]+', caseSensitive: false),
          (m) => '${m[1]}[REDACTED]',
        );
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

  static bool _referencesSessionEnv(Map<String, Object?> config) {
    bool matches(Object? value) {
      if (value is String) {
        return value.contains(r'${BAOCODE_SESSION_ID') ||
            value.contains(r'${CLAUDE_CODE_SESSION_ID') ||
            value.contains(r'${BAOCODE_SCHEDULE_') ||
            value.contains(r'${BAOCODE_SCHEDULER_');
      }
      if (value is List) return value.any(matches);
      if (value is Map) return value.values.any(matches);
      return false;
    }

    return matches(config);
  }

  static bool _referencesWorkspaceOrRelativePath(
    Map<String, Object?> config,
    Map<String, String> environment,
  ) {
    if (_referencesWorkspacePlaceholder(config)) return true;
    final rawCwd = asText(config['cwd']);
    if (rawCwd != null) {
      final expanded = McpManager.expandEnv(rawCwd, environment);
      if (!p.isAbsolute(expanded)) return true;
    }
    final rawCmd = asString(config['command']);
    if (rawCmd != null) {
      final expanded = McpManager.expandEnv(rawCmd, environment).trim();
      if (_isRelativePathToken(expanded, isCommand: true)) return true;
    }
    for (final item in asList(config['args'])) {
      final expanded = McpManager.expandEnv('$item', environment).trim();
      if (_isRelativePathToken(expanded)) return true;
    }
    return false;
  }

  static bool _referencesWorkspacePlaceholder(Map<String, Object?> config) {
    bool matches(Object? value) {
      if (value is String) {
        return value.contains(r'${workspaceFolder}') ||
            value.contains(r'${cwd}');
      }
      if (value is List) return value.any(matches);
      if (value is Map) return value.values.any(matches);
      return false;
    }

    return matches(config);
  }

  static Map<String, Object?> _replaceWorkspacePlaceholders(
    Map<String, Object?> config,
    String cwd,
  ) {
    Object? walk(Object? value) {
      if (value is String) {
        return value
            .replaceAll(r'${workspaceFolder}', cwd)
            .replaceAll(r'${cwd}', cwd);
      }
      if (value is List) return [for (final item in value) walk(item)];
      if (value is Map) {
        return {
          for (final MapEntry(:key, :value) in value.entries)
            '$key': walk(value),
        };
      }
      return value;
    }

    return (walk(config)! as Map).cast<String, Object?>();
  }

  static final RegExp _urlSchemePattern = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9+.-]*://',
  );
  static final RegExp _windowsDriveAbsolute = RegExp(r'^[a-zA-Z]:[\\/]');
  static final RegExp _scopedNpmPackage = RegExp(
    r'^@[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+(?:@[^\s/\\]+)?$',
  );
  static const _relativeFileExtensions = {
    '.js',
    '.mjs',
    '.cjs',
    '.ts',
    '.mts',
    '.cts',
    '.py',
    '.pyw',
    '.sh',
    '.bash',
    '.zsh',
    '.bat',
    '.cmd',
    '.ps1',
    '.rb',
    '.pl',
    '.php',
    '.lua',
    '.jar',
    '.json',
    '.jsonc',
    '.yaml',
    '.yml',
    '.toml',
    '.ini',
    '.cfg',
    '.conf',
    '.env',
    '.db',
    '.sqlite',
    '.sqlite3',
    '.sock',
  };

  static bool _isAbsoluteAnyPlatform(String token) =>
      token.startsWith('/') ||
      token.startsWith(r'\\') ||
      _windowsDriveAbsolute.hasMatch(token) ||
      p.isAbsolute(token);

  static bool _isRelativePathToken(String token, {bool isCommand = false}) {
    if (token.isEmpty) return false;
    if (token == '.' || token == '..') return true;
    if (token.startsWith('./') ||
        token.startsWith('../') ||
        token.startsWith(r'.\') ||
        token.startsWith(r'..\')) {
      return true;
    }
    if (!isCommand) {
      final eq = token.indexOf('=');
      if (eq > 0 && token.startsWith('-')) {
        return _isRelativePathToken(token.substring(eq + 1));
      }
      if (token.startsWith('-')) return false;
    }
    if (_urlSchemePattern.hasMatch(token)) return false;
    if (_isAbsoluteAnyPlatform(token)) return false;
    if (token.startsWith('~/') || token.startsWith(r'~\')) return false;
    if (_scopedNpmPackage.hasMatch(token)) return false;

    // Any remaining token with a path separator (`scripts/mcp.sh`,
    // `tools/mcp.py`, `dist\index.js`) resolves relative to `cwd`.
    if (token.contains('/') || token.contains(r'\')) {
      return true;
    }
    // For bare command names (e.g. `node`, `npx`, `npx.cmd`, `python.exe`),
    // PATH resolution applies rather than `cwd`. For bare arguments (e.g.
    // `server.js`, `mcp.py`, `config.json`), treat local script/config files
    // as workspace-relative.
    if (isCommand) return false;
    final lower = token.toLowerCase();
    for (final ext in _relativeFileExtensions) {
      if (lower.endsWith(ext) && lower.length > ext.length) {
        return true;
      }
    }
    return false;
  }

  static String _expandWithWorkspace(
    String value,
    Map<String, String> environment,
    String cwd,
  ) => McpManager.expandEnv(
    value.replaceAll(r'${workspaceFolder}', cwd).replaceAll(r'${cwd}', cwd),
    environment,
  );

  static String _normalizeCwd(String cwd) {
    final normalized = p.normalize(cwd);
    return normalized;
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

  static Map<String, Set<String>> _copyToolSets(Map<String, Set<String>> src) =>
      {for (final MapEntry(:key, :value) in src.entries) key: Set.of(value)};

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

class _PoolSession {
  _PoolSession({
    required this.sessionKey,
    required this.cwd,
    required this.roots,
    required this.bindings,
    required this.projectDisabledServers,
    required this.disabledServers,
    required this.disabledTools,
    required this.deniedRules,
  });

  final String sessionKey;
  final String cwd;
  final List<String> roots;
  final Map<String, _SessionServerBinding> bindings;
  Set<String> projectDisabledServers;
  Set<String> disabledServers;
  Map<String, Set<String>> disabledTools;
  Set<String> deniedRules;

  bool isServerDisabled(String name) {
    if (projectDisabledServers.contains(name)) return true;
    if (disabledServers.contains(name)) return true;
    final norm = mcpNormalize(name);
    if (disabledServers.contains(norm)) return true;
    return deniedRules.contains('mcp__$norm');
  }

  bool isToolDisabled(String server, String tool) {
    if (isServerDisabled(server)) return true;
    final byExact = disabledTools[server];
    if (byExact != null && byExact.contains(tool)) return true;
    final normServer = mcpNormalize(server);
    final normTool = mcpNormalize(tool);
    final byNorm = disabledTools[normServer];
    if (byNorm != null &&
        (byNorm.contains(tool) || byNorm.contains(normTool))) {
      return true;
    }
    return deniedRules.contains(mcpToolName(server, tool));
  }
}

class _SessionServerBinding {
  _SessionServerBinding({
    required this.name,
    required this.scope,
    required this.originalType,
    required this.config,
    required this.entry,
  });

  final String name;
  final String scope;
  final String originalType;
  final Map<String, Object?> config;
  final _PoolEntry entry;
}

class _PoolEntry {
  _PoolEntry({
    required this.key,
    required this.templateServer,
    required this.cwd,
    required this.environment,
    required this.commandEnvironment,
    required this.oauth,
  });

  final McpPoolKey key;
  final McpServer templateServer;
  final String cwd;
  final Map<String, String> environment;
  final Map<String, String> commandEnvironment;
  final McpOAuth? oauth;

  final Set<String> sessions = {};
  final Map<String, List<String>> sessionRoots = {};
  List<String> activeRoots = const [];

  McpTransport? transport;
  JsonRpcPeer? peer;
  StreamSubscription<Map<String, Object?>>? subscription;
  int connectGeneration = 0;
  Future<JsonRpcPeer>? connecting;
  Future<void>? disconnecting;
  Future<McpCachedSchema>? probing;
  Map<String, Object?>? initResult;
  List<Map<String, Object?>> lastTools = const [];
  String lastStatus = 'pending';
  String? lastError;
  List<String>? secrets;
  int inFlightCalls = 0;
  DateTime? lastActivity;
  DateTime? idleTimerDeadline;
  Timer? idleTimer;

  bool get isLive => peer != null && !peer!.closed && initResult != null;

  void cancelIdleTimer() {
    idleTimer?.cancel();
    idleTimer = null;
    idleTimerDeadline = null;
  }
}
