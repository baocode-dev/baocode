import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../config/extensions.dart';
import '../config/paths.dart';
import '../config/settings.dart';
import '../engine/session.dart';
import '../hooks/hooks.dart';
import '../util/cancel.dart';
import '../util/json.dart';
import '../util/processes.dart';
import 'host_mcp_hub.dart';
import 'jsonrpc.dart';
import 'mcp_bridge.dart';
import 'oauth.dart';
import 'transports.dart';

/// The MCP protocol version asked for.
const mcpProtocolVersion = '2025-06-18';

/// [name] as it may be part of a tool's name: what is not a letter, a
/// digit, `_` or `-` made `_`.
String mcpNormalize(String name) =>
    name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

/// The name the model calls [tool] of [server] by.
String mcpToolName(String server, String tool) =>
    'mcp__${mcpNormalize(server)}__${mcpNormalize(tool)}';

/// One MCP server: how it is set up, and where its connection stands.
class McpServer {
  McpServer({required this.name, required this.scope, required this.config});

  final String name;

  /// `user`, `project`, `local`, `plugin`, `sdk`, `managed`.
  final String scope;
  final Map<String, Object?> config;

  /// `pending`, `connected`, `failed`, `needs-auth`, `disabled`.
  String status = 'pending';
  String? error;
  Map<String, Object?> serverInfo = const {};
  Map<String, Object?> capabilities = const {};
  String? instructions;
  List<Map<String, Object?>> tools = const [];
  List<Map<String, Object?>> resources = const [];
  List<Map<String, Object?>> prompts = const [];

  McpTransport? transport;
  JsonRpcPeer? peer;
  Uri? resourceMetadata;

  String get type =>
      asString(config['type']) ?? (config['url'] != null ? 'http' : 'stdio');

  /// Its URL, its `${VAR}`s filled in from [env].
  Uri? urlIn(Map<String, String> env) => switch (asString(config['url'])) {
    final url? => Uri.tryParse(McpManager.expandEnv(url, env)),
    null => null,
  };

  bool get connected => status == 'connected';

  Map<String, Object?> toStatus() {
    final isHub = config['baocodeHub'] == true;
    final reportedType = isHub
        ? (asString(config['originalType']) ?? 'stdio')
        : type;
    final safeError = error == null
        ? null
        : McpManager.redactHubText(
            error!,
            hubUrl: isHub ? asString(config['url']) : null,
          );
    return {
      'name': name,
      'status': status,
      'scope': scope,
      if (serverInfo.isNotEmpty)
        'serverInfo': {
          'name': serverInfo['name'],
          'version': serverInfo['version'],
        },
      'tools': [
        for (final tool in tools)
          {
            'name': tool['name'],
            if (tool['annotations'] != null) 'annotations': tool['annotations'],
          },
      ],
      'error': ?safeError,
      // As configured: never expose loopback hub token URL or variable values.
      'config': {
        'type': reportedType,
        if (!isHub && asString(config['url']) != null) 'url': config['url'],
      },
    };
  }
}

/// The session's MCP servers: read from where Claude Code keeps them,
/// connected, their tools offered to the model, and switched off, on and
/// signed in to as the host asks.
class McpManager {
  McpManager(this.session, {this.transportFactory})
    : oauth = McpOAuth(
        storeFile: p.join(session.paths.configDir, '.baocode-mcp-oauth.json'),
        environment: session.environment,
      );

  final AgentSession session;
  final McpTransport Function(McpServer server)? transportFactory;
  final McpOAuth oauth;
  final Map<String, McpServer> servers = {};
  final Set<Future<void>> _inFlightConnects = {};
  final Set<Future<void>> _inFlightRefreshes = {};
  bool _closed = false;

  /// Whether [close] has been called; once closed, no new transports start.
  bool get isClosed => _closed;

  /// Waits for any in-flight `notifications/*/list_changed` refresh to settle.
  /// Returns immediately when no refresh is running.
  Future<void> waitForPendingRefresh() async {
    if (_inFlightRefreshes.isEmpty) return;
    await Future.wait(List.of(_inFlightRefreshes))
        .timeout(const Duration(seconds: 5), onTimeout: () => const []);
  }

  /// Told when the tools on offer change.
  void Function()? onToolsChanged;

  static Duration _timeout(
    Map<String, String> env,
    String name,
    int fallbackMs,
  ) => Duration(milliseconds: asInt(env[name]) ?? fallbackMs);

  static final RegExp _hubUrlPattern = RegExp(
    r'''https?://(?:127\.0\.0\.1|localhost|\[::1\]):\d+/mcp/[^\s'"`,;)\]}>]+''',
    caseSensitive: false,
  );

  /// Redacts any local `HostMcpHub` loopback URL or embedded bearer token from
  /// [text] before exposing errors in `mcp_status` or UI surfaces.
  static String redactHubText(String text, {String? hubUrl}) {
    var out = text.replaceAll(_hubUrlPattern, '[hub-mcp]');
    if (hubUrl != null && hubUrl.isNotEmpty) {
      out = out.replaceAll(hubUrl, '[hub-mcp]');
      final uri = Uri.tryParse(hubUrl);
      if (uri != null &&
          uri.pathSegments.length >= 2 &&
          uri.pathSegments.first == 'mcp') {
        final token = uri.pathSegments[1];
        if (token.length >= 8) {
          out = out.replaceAll(token, '[REDACTED]');
        }
      }
    }
    return out;
  }

  /// Whether an enterprise `managed-mcp.json` file exists in [managedDir] with
  /// content that cannot be cleanly enumerated into `--mcp-config` (for
  /// example malformed JSON or policy-only fields without `mcpServers`).
  static bool hasUnsupportedManagedMcp([String? managedDir]) {
    final file = File(
      p.join(managedDir ?? AgentPaths.managedDir, 'managed-mcp.json'),
    );
    if (!file.existsSync()) return false;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return true;
      final hasServers = decoded['mcpServers'] is Map;
      final hasExtraPolicyKeys = decoded.keys.any((k) => k != 'mcpServers');
      return !hasServers || hasExtraPolicyKeys;
    } on Object {
      return true;
    }
  }

  /// Discovers the MCP servers configured for [cwd]: user (`~/.claude.json`),
  /// project (`.mcp.json`, excluding `disabledMcpjsonServers`), local
  /// (`~/.claude.json` `projects[cwd]`), flag (`flagSettings['mcpServers']`),
  /// installed Claude [plugins] (`plugin:<name>:<key>`), [extraServers] (such
  /// as enabled BaoCode plugins' validated `manifest.mcpServers`), enterprise
  /// `managed-mcp.json`, and [sdkServers]. When [strictMcpConfig] is true,
  /// only flag and [sdkServers] are included.
  static Map<String, McpServer> discoverConfigured({
    required AgentPaths paths,
    required String cwd,
    required AgentSettings settings,
    required List<Plugin> plugins,
    List<String> sdkServers = const [],
    bool strictMcpConfig = false,
    Map<String, Map<String, Object?>> extraServers = const {},
    String extraScope = 'plugin',
    String? managedDir,
  }) {
    final found = <String, McpServer>{};
    void add(String scope, Map<String, Object?> servers) {
      for (final MapEntry(key: name, value: config) in servers.entries) {
        if (config is! Map) continue;
        found[name] = McpServer(
          name: name,
          scope: scope,
          config: config.cast<String, Object?>(),
        );
      }
    }

    if (strictMcpConfig) {
      add('flag', asMap(settings.layer(SettingsSource.flag)['mcpServers']));
      for (final name in sdkServers) {
        found[name] = McpServer(
          name: name,
          scope: 'sdk',
          config: {'type': 'sdk', 'name': name},
        );
      }
      return found;
    }
    final claudeJson = AgentSettings.readJson(paths.claudeJson);
    final project = asMap(asMap(claudeJson['projects'])[cwd]);
    add('user', asMap(claudeJson['mcpServers']));
    final mcpJson = AgentSettings.readJson(p.join(cwd, '.mcp.json'));
    final rejected = {
      ...asList(project['disabledMcpjsonServers']).whereType<String>(),
      ...asList(settings['disabledMcpjsonServers']).whereType<String>(),
    };
    add('project', {
      for (final MapEntry(:key, :value) in asMap(mcpJson['mcpServers']).entries)
        if (!rejected.contains(key)) key: value,
    });
    add('local', asMap(project['mcpServers']));
    add('flag', asMap(settings.layer(SettingsSource.flag)['mcpServers']));
    for (final plugin in plugins) {
      add('plugin', {
        for (final MapEntry(:key, :value) in plugin.mcpServers.entries)
          'plugin:${plugin.name}:$key': value,
      });
    }
    add(extraScope, extraServers);
    final managedJson = AgentSettings.readJson(
      p.join(managedDir ?? AgentPaths.managedDir, 'managed-mcp.json'),
    );
    add('managed', asMap(managedJson['mcpServers']));
    for (final name in sdkServers) {
      found[name] = McpServer(
        name: name,
        scope: 'sdk',
        config: {'type': 'sdk', 'name': name},
      );
    }
    return found;
  }

  /// Names listed in `~/.claude.json` `projects[cwd].disabledMcpServers`.
  static Set<String> disabledServerNames(AgentPaths paths, String cwd) {
    final claudeJson = AgentSettings.readJson(paths.claudeJson);
    final project = asMap(asMap(claudeJson['projects'])[cwd]);
    return {...asList(project['disabledMcpServers']).whereType<String>()};
  }

  /// Subprocess environment for MCP servers: [base] overlaid with
  /// [settings] `env`, withholding provider API keys introduced by [settings]
  /// (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`).
  static Map<String, String> commandEnvironmentFor(
    Map<String, String> base,
    AgentSettings settings,
  ) => caseFoldedEnvironment({
    ...base,
    for (final MapEntry(:key, :value) in settings.env.entries)
      if ((key != 'ANTHROPIC_API_KEY' && key != 'ANTHROPIC_AUTH_TOKEN') ||
          base[key] == value)
        key: value,
    'CLAUDECODE': '1',
    'CLAUDE_CODE_ENTRYPOINT': 'baocode-dart',
    'GIT_EDITOR': 'true',
  });

  /// Discovers non-SDK MCP servers and resolved environments for a session in
  /// [cwd] without instantiating an [AgentSession] (used by `HostMcpHub` and
  /// desktop transports).
  ///
  /// When [stdioOnly] is true, only `stdio` servers are returned in `servers`
  /// while non-stdio (`http`/`streamable-http`/`sse`) servers are returned
  /// separately in `remoteServers` so callers can proxy stdio through
  /// `HostMcpHub` while preserving native HTTP/OAuth handling.
  static ({
    Map<String, McpServer> servers,
    Map<String, McpServer> remoteServers,
    Map<String, String> environment,
    Map<String, String> commandEnvironment,
    Set<String> projectDisabledServers,
    String oauthStoreFile,
  })
  discoverSessionServers({
    required Map<String, String> environment,
    required String cwd,
    String? configDir,
    Map<String, Object?> flagSettings = const {},
    bool strictMcpConfig = false,
    Map<String, Map<String, Object?>> extraServers = const {},
    String extraScope = 'plugin',
    bool stdioOnly = false,
    String? managedDir,
  }) {
    final paths = AgentPaths.from(environment, configDir: configDir);
    final settings = AgentSettings(paths: paths, cwd: cwd, flag: flagSettings);
    final plugins = strictMcpConfig
        ? const <Plugin>[]
        : loadPlugins(paths, settings);
    final all = discoverConfigured(
      paths: paths,
      cwd: cwd,
      settings: settings,
      plugins: plugins,
      strictMcpConfig: strictMcpConfig,
      extraServers: extraServers,
      extraScope: extraScope,
      managedDir: managedDir,
    )..removeWhere((_, server) => server.type == 'sdk');
    final projectDisabled = disabledServerNames(paths, cwd);
    final commandEnv = commandEnvironmentFor(environment, settings);
    final expandEnv = caseFoldedEnvironment({
      ...environment,
      for (final MapEntry(:key, :value) in settings.env.entries)
        if ((key != 'ANTHROPIC_API_KEY' && key != 'ANTHROPIC_AUTH_TOKEN') ||
            environment[key] == value)
          key: value,
    });
    if (!stdioOnly) {
      return (
        servers: all,
        remoteServers: const {},
        environment: expandEnv,
        commandEnvironment: commandEnv,
        projectDisabledServers: projectDisabled,
        oauthStoreFile: p.join(paths.configDir, '.baocode-mcp-oauth.json'),
      );
    }
    final stdio = <String, McpServer>{};
    final remote = <String, McpServer>{};
    for (final MapEntry(:key, :value) in all.entries) {
      if (value.type == 'stdio') {
        stdio[key] = value;
      } else {
        remote[key] = value;
      }
    }
    return (
      servers: stdio,
      remoteServers: remote,
      environment: expandEnv,
      commandEnvironment: commandEnv,
      projectDisabledServers: projectDisabled,
      oauthStoreFile: p.join(paths.configDir, '.baocode-mcp-oauth.json'),
    );
  }

  /// Creates the [McpTransport] for [server].
  static McpTransport createTransport(
    McpServer server, {
    required Map<String, String> environment,
    required Map<String, String> commandEnvironment,
    required String cwd,
    McpOAuth? oauth,
    bool forceHubReconnect = false,
    bool syncHubProjectEnabled = false,
    Future<Map<String, Object?>> Function(
      String subtype,
      Map<String, Object?> fields,
    )?
    hostRequest,
  }) {
    final config = server.config;
    Map<String, String> strings(Object? map) => {
      for (final MapEntry(:key, :value) in asMap(map).entries)
        if (value != null) key: expandEnv('$value', environment),
    };
    Uri requireHttpUrl() {
      final url = server.urlIn(environment);
      if (url == null ||
          (url.scheme != 'http' && url.scheme != 'https') ||
          url.host.isEmpty) {
        throw const JsonRpcError('Invalid MCP server URL');
      }
      return url;
    }

    switch (server.type) {
      case 'sdk':
        if (hostRequest == null) {
          throw const JsonRpcError('SDK MCP transport is unavailable');
        }
        return SdkTransport(
          asString(config['name']) ?? server.name,
          hostRequest,
        );
      case 'http' || 'streamable-http':
        final url = requireHttpUrl();
        final isHub = config['baocodeHub'] == true;
        final requestTimeout = isHub
            ? _timeout(environment, 'MCP_TOOL_TIMEOUT', 300000) +
                  const Duration(seconds: 30)
            : const Duration(seconds: 60);
        final oneShotHeaders = <String, String>{
          if (isHub && forceHubReconnect) hubMcpReconnectHeader: '1',
          if (isHub && syncHubProjectEnabled)
            hubMcpProjectToggleHeader: 'enable',
        };
        return StreamableHttpTransport(
          url,
          headers: strings(config['headers']),
          environment: environment,
          requestTimeout: requestTimeout,
          oneShotInitHeaders: oneShotHeaders,
          auth: isHub || oauth == null
              ? null
              : () => oauth.headers(McpOAuth.keyOf(server.name, url)),
        );
      case 'sse':
        final url = requireHttpUrl();
        return SseTransport(
          url,
          headers: strings(config['headers']),
          environment: environment,
          auth: oauth == null
              ? null
              : () => oauth.headers(McpOAuth.keyOf(server.name, url)),
        );
      default:
        final command = asString(config['command']);
        if (command == null || command.trim().isEmpty) {
          throw const JsonRpcError('No command to run');
        }
        final rawCwd = asText(config['cwd']);
        final workingDirectory = rawCwd == null
            ? cwd
            : p.normalize(
                p.isAbsolute(expandEnv(rawCwd, environment))
                    ? expandEnv(rawCwd, environment)
                    : p.join(cwd, expandEnv(rawCwd, environment)),
              );
        return StdioTransport(
          command: expandEnv(command, environment),
          arguments: [
            for (final arg in asList(config['args']))
              expandEnv('$arg', environment),
          ],
          environment: caseFoldedEnvironment({
            ...commandEnvironment,
            ...strings(config['env']),
          }),
          workingDirectory: workingDirectory,
        );
    }
  }

  /// The servers set up for the session, as Claude Code finds them: the
  /// user's, the project's (`.mcp.json`), this folder's own in
  /// `~/.claude.json`, the plugins', the host's.
  Map<String, McpServer> configured() {
    final found = discoverConfigured(
      paths: session.paths,
      cwd: session.cwd,
      settings: session.settings,
      plugins: session.plugins,
      sdkServers: session.sdkServers,
      strictMcpConfig: session.options.strictMcpConfig,
    );
    if (session.options.hubMcpServers case final hubServers?) {
      for (final MapEntry(:key, :value) in hubServers.entries) {
        if (found[key]?.type == 'sdk') continue;
        final scope = asString(value['scope']) ?? found[key]?.scope ?? 'user';
        found[key] = McpServer(name: key, scope: scope, config: value);
      }
    }
    return found;
  }

  Set<String> get _disabled => disabledServerNames(session.paths, session.cwd);

  bool _isDisabledByFlag(McpServer server) {
    if (server.config['baocodeHub'] != true) return false;
    final flag = session.settings.layer(SettingsSource.flag);
    final norm = mcpNormalize(server.name);
    final disabledServers = McpBridge.disabledServersFromSettings(flag);
    if (disabledServers.contains(server.name) ||
        disabledServers.contains(norm)) {
      return true;
    }
    final denied = McpBridge.deniedRulesFromSettings(flag);
    return denied.contains('mcp__$norm');
  }

  /// Connects every server set up, at once; returns when each has
  /// connected or failed.
  Future<void> start() async {
    if (_closed) return;
    final disabled = _disabled;
    for (final server in configured().values) {
      if (_closed) return;
      servers[server.name] = server;
      if (disabled.contains(server.name) || _isDisabledByFlag(server)) {
        server.status = 'disabled';
      }
    }
    await Future.wait([
      for (final server in servers.values)
        if (!_closed && server.status != 'disabled') connect(server),
    ]);
  }

  /// Connects the servers set up since the session began (a plugin's,
  /// installed meanwhile).
  Future<void> connectNew() async {
    if (_closed) return;
    final disabled = _disabled;
    final added = [
      for (final server in configured().values)
        if (!servers.containsKey(server.name)) server,
    ];
    for (final server in added) {
      if (_closed) return;
      servers[server.name] = server;
      if (disabled.contains(server.name) || _isDisabledByFlag(server)) {
        server.status = 'disabled';
      }
    }
    await Future.wait([
      for (final server in added)
        if (!_closed && server.status != 'disabled') connect(server),
    ]);
  }

  /// Synchronizes Hub-managed servers whose enabled/disabled state changed
  /// after an `apply_flag_settings` update (`permissions.deny` or
  /// `claudeCode.disabledMcpServers`).
  Future<void> syncFlagDisabled() async {
    if (_closed) return;
    final projectDisabled = _disabled;
    final toConnect = <McpServer>[];
    final toDisconnect = <McpServer>[];
    for (final server in servers.values) {
      if (server.config['baocodeHub'] != true) continue;
      final shouldDisable =
          projectDisabled.contains(server.name) || _isDisabledByFlag(server);
      if (shouldDisable && server.status != 'disabled') {
        toDisconnect.add(server);
      } else if (!shouldDisable && server.status == 'disabled') {
        toConnect.add(server);
      }
    }
    for (final server in toDisconnect) {
      await _disconnect(server);
      server
        ..status = 'disabled'
        ..error = null;
    }
    if (toConnect.isNotEmpty) {
      await Future.wait([
        for (final server in toConnect)
          if (!_closed) connect(server),
      ]);
    }
    if ((toDisconnect.isNotEmpty || toConnect.isNotEmpty) && !_closed) {
      onToolsChanged?.call();
    }
  }

  /// Connects [server] (again).
  Future<void> connect(
    McpServer server, {
    bool forceHubReconnect = false,
    bool syncHubProjectEnabled = false,
  }) {
    if (_closed) return Future.value();
    late final Future<void> run;
    run = _connectImpl(
      server,
      forceHubReconnect: forceHubReconnect,
      syncHubProjectEnabled: syncHubProjectEnabled,
    ).whenComplete(() => _inFlightConnects.remove(run));
    _inFlightConnects.add(run);
    return run;
  }

  Future<void> _connectImpl(
    McpServer server, {
    bool forceHubReconnect = false,
    bool syncHubProjectEnabled = false,
  }) async {
    await _disconnect(server);
    if (_closed) return;
    server
      ..status = 'pending'
      ..error = null;
    final env = session.environment;
    McpTransport? transport;
    JsonRpcPeer? peer;
    try {
      if (_closed) return;
      transport = server.transport = _transport(
        server,
        forceHubReconnect: forceHubReconnect,
        syncHubProjectEnabled: syncHubProjectEnabled,
      );
      peer = server.peer = JsonRpcPeer(transport.send);
      final activeTransport = transport;
      final activePeer = peer;
      peer.onRequest = (method, params) =>
          _serverRequest(server, method, params);
      peer.onNotification = (method, params) =>
          _notified(server, method, params);
      transport.messages.listen(
        activePeer.receive,
        onDone: () {
          activePeer.close('the server closed the connection');
          if (!_closed &&
              identical(server.peer, activePeer) &&
              server.status == 'connected') {
            server
              ..status = 'failed'
              ..error = redactHubText(
                activeTransport.detail ?? 'The connection closed',
                hubUrl: server.config['baocodeHub'] == true
                    ? asString(server.config['url'])
                    : null,
              );
            onToolsChanged?.call();
          }
        },
      );
      final connectTimeout = _timeout(env, 'MCP_TIMEOUT', 30000);
      await transport.start().timeout(
        connectTimeout,
        onTimeout: () => throw JsonRpcTimeout('start', connectTimeout),
      );
      if (_closed || !identical(server.transport, transport)) {
        peer.close('closed');
        if (identical(server.transport, transport)) {
          await _disconnect(server);
        } else {
          await transport.close().catchError((Object _) {});
        }
        return;
      }
      final init = await peer.request('initialize', {
        'protocolVersion': mcpProtocolVersion,
        'capabilities': {
          'roots': {'listChanged': true},
          'elicitation': <String, Object?>{},
        },
        'clientInfo': {'name': 'baocode-agent', 'version': '1.0.0'},
      }, connectTimeout);
      if (_closed || !identical(server.transport, transport)) {
        peer.close('closed');
        if (identical(server.transport, transport)) {
          await _disconnect(server);
        } else {
          await transport.close().catchError((Object _) {});
        }
        return;
      }
      if (transport case final StreamableHttpTransport http) {
        http.protocolVersion =
            asString(init['protocolVersion']) ?? mcpProtocolVersion;
      }
      server
        ..serverInfo = asMap(init['serverInfo'])
        ..capabilities = asMap(init['capabilities'])
        ..instructions = asText(init['instructions']);
      await peer.notify('notifications/initialized');
      await _list(server);
      if (_closed || !identical(server.transport, transport)) {
        peer.close('closed');
        if (identical(server.transport, transport)) {
          await _disconnect(server);
        } else {
          await transport.close().catchError((Object _) {});
        }
        return;
      }
      server.status = 'connected';
    } on McpUnauthorized catch (error) {
      if (_closed) {
        peer?.close('closed');
        await transport?.close().catchError((Object _) {});
        return;
      }
      server
        ..status = 'needs-auth'
        ..resourceMetadata = error.resourceMetadata
        ..error = null;
      await _disconnect(server, keepStatus: true);
    } on Object catch (error) {
      if (_closed) {
        peer?.close('closed');
        await transport?.close().catchError((Object _) {});
        return;
      }
      server
        ..status = 'failed'
        ..error = redactHubText(
          ['$error', ?server.transport?.detail].join('\n'),
          hubUrl: server.config['baocodeHub'] == true
              ? asString(server.config['url'])
              : null,
        );
      await _disconnect(server, keepStatus: true);
    }
    if (!_closed) onToolsChanged?.call();
  }

  McpTransport _transport(
    McpServer server, {
    bool forceHubReconnect = false,
    bool syncHubProjectEnabled = false,
  }) =>
      transportFactory?.call(server) ??
      createTransport(
        server,
        environment: session.environment,
        commandEnvironment: session.commandEnvironment,
        cwd: session.cwd,
        oauth: oauth,
        forceHubReconnect: forceHubReconnect,
        syncHubProjectEnabled: syncHubProjectEnabled,
        hostRequest: session.hostRequest,
      );

  /// [text] with `${VAR}` and `${VAR:-default}` filled in from [env].
  static String expandEnv(String text, Map<String, String> env) =>
      text.replaceAllMapped(
        RegExp(r'\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}'),
        (m) {
          final value = env[m[1]!] ?? Platform.environment[m[1]!];
          return value != null && value.isNotEmpty ? value : (m[2] ?? '');
        },
      );

  Future<void> _list(McpServer server) async {
    final peer = server.peer!;
    final timeout = _timeout(session.environment, 'MCP_TIMEOUT', 30000);
    Future<List<Map<String, Object?>>> all(String method, String key) async {
      final out = <Map<String, Object?>>[];
      String? cursor;
      for (var page = 0; page < 20; page++) {
        final result = await peer.request(method, {'cursor': ?cursor}, timeout);
        final items = result[key];
        if (items is! List<Object?>) throw const FormatException();
        out.addAll(items.map(asMap));
        cursor = asString(result['nextCursor']);
        if (cursor == null) break;
      }
      return out;
    }

    final caps = server.capabilities;
    if (caps.containsKey('tools') || caps.isEmpty) {
      try {
        final tools = await all('tools/list', 'tools');
        if (server.peer != peer || peer.closed) return;
        server
          ..tools = tools
          ..error = null;
      } on McpUnauthorized {
        rethrow;
      } on Object catch (error) {
        if (server.peer != peer || peer.closed) return;
        // Keep other capabilities and the last successful list on refresh.
        // A server's error body can contain credentials: show only its code.
        server.error = switch (error) {
          JsonRpcError(code: -32601) when caps.isEmpty => null,
          JsonRpcError(code: final code?) => 'tools/list failed (code $code)',
          JsonRpcTimeout() => 'tools/list timed out',
          FormatException() => 'tools/list: invalid response',
          _ => 'tools/list failed',
        };
      }
    }
    server.resources = caps.containsKey('resources')
        ? await all(
            'resources/list',
            'resources',
          ).catchError((_) => <Map<String, Object?>>[])
        : const [];
    server.prompts = caps.containsKey('prompts')
        ? await all(
            'prompts/list',
            'prompts',
          ).catchError((_) => <Map<String, Object?>>[])
        : const [];
  }

  Future<Object?> _serverRequest(
    McpServer server,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'ping':
        return <String, Object?>{};
      case 'roots/list':
        return {
          'roots': [
            for (final dir in session.workingDirectories)
              {'uri': Uri.directory(dir).toString(), 'name': p.basename(dir)},
          ],
        };
      case 'elicitation/create':
        final asked = {
          'mcp_server_name': server.name,
          'message': params['message'],
          'mode': params['mode'] ?? (params['url'] != null ? 'url' : 'form'),
          'requested_schema': ?params['requestedSchema'],
          'url': ?params['url'],
        };
        if (session.hooks.has(HookEvent.elicitation)) {
          final hook = await session.hooks.run(
            HookEvent.elicitation,
            asked,
            query: server.name,
          );
          if (hook.blocked) return {'action': 'decline'};
        }
        final answer = await session.hostRequest('elicitation', {
          'mcp_server_name': server.name,
          'message': params['message'],
          'mode': params['mode'] ?? (params['url'] != null ? 'url' : 'form'),
          'requested_schema': ?params['requestedSchema'],
          'url': ?params['url'],
          'elicitation_id': ?params['elicitationId'],
        });
        session.hooks.notify(HookEvent.elicitationResult, {
          'mcp_server_name': server.name,
          'action': answer['action'] ?? 'cancel',
          'content': ?answer['content'],
        }, query: server.name);
        return {
          'action': answer['action'] ?? 'cancel',
          if (answer['content'] != null) 'content': answer['content'],
        };
    }
    throw JsonRpcError('Method not found: $method', code: -32601);
  }

  void _notified(McpServer server, String method, Map<String, Object?> params) {
    switch (method) {
      case 'notifications/tools/list_changed' ||
          'notifications/resources/list_changed' ||
          'notifications/prompts/list_changed':
        late final Future<void> refresh;
        refresh = _list(server)
            .then((_) => onToolsChanged?.call())
            .catchError((Object _) {})
            .whenComplete(() => _inFlightRefreshes.remove(refresh));
        _inFlightRefreshes.add(refresh);
        unawaited(refresh);
    }
  }

  Future<void> _disconnect(McpServer server, {bool keepStatus = false}) async {
    final transport = server.transport;
    server.peer?.close();
    server.peer = null;
    server.transport = null;
    if (!keepStatus) {
      server.tools = const [];
      server.resources = const [];
      server.prompts = const [];
    }
    if (transport != null) {
      try {
        await transport.close();
      } on Object {
        // Gone already.
      }
    }
  }

  /// `mcp_status`'s answer.
  Map<String, Object?> status() => {
    'mcpServers': [for (final server in servers.values) server.toStatus()],
  };

  /// Switches [name] off or on, for this folder from now on.
  Future<void> toggle(String name, bool enabled) async {
    if (_closed) return;
    final server = servers[name];
    if (server == null) throw StateError('No MCP server named $name');
    AgentSettings.editJson(session.paths.claudeJson, (json) {
      final projects = {...asMap(json['projects'])};
      final project = {...asMap(projects[session.cwd])};
      final disabled = [
        ...asList(project['disabledMcpServers']).whereType<String>(),
      ];
      disabled.remove(name);
      if (!enabled) disabled.add(name);
      project['disabledMcpServers'] = disabled;
      projects[session.cwd] = project;
      json['projects'] = projects;
    });
    final isHub = server.config['baocodeHub'] == true;
    if (enabled) {
      if (_isDisabledByFlag(server)) {
        if (isHub) await _notifyHubProjectToggle(server, enabled: true);
        server
          ..status = 'disabled'
          ..error = null;
        if (!_closed) onToolsChanged?.call();
      } else {
        await connect(server, syncHubProjectEnabled: isHub);
      }
    } else {
      await _disconnect(server);
      if (isHub) await _notifyHubProjectToggle(server, enabled: false);
      server
        ..status = 'disabled'
        ..error = null;
      if (!_closed) onToolsChanged?.call();
    }
  }

  Future<void> _notifyHubProjectToggle(
    McpServer server, {
    required bool enabled,
  }) async {
    final url = server.urlIn(session.environment);
    if (url == null ||
        (url.scheme != 'http' && url.scheme != 'https') ||
        url.host.isEmpty) {
      return;
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    try {
      final request = await client
          .deleteUrl(url)
          .timeout(const Duration(seconds: 2));
      for (final MapEntry(:key, :value) in asMap(
        server.config['headers'],
      ).entries) {
        if (value != null) {
          request.headers.set(key, expandEnv('$value', session.environment));
        }
      }
      request.headers.set(
        hubMcpProjectToggleHeader,
        enabled ? 'enable' : 'disable',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      await response.drain<void>().timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    } on Object {
      // Best-effort notification to the local hub; never fails local toggle.
    } finally {
      client.close(force: true);
    }
  }

  Future<void> reconnect(String name) async {
    if (_closed) return;
    final server = servers[name];
    if (server == null) throw StateError('No MCP server named $name');
    await connect(
      server,
      forceHubReconnect: server.config['baocodeHub'] == true,
    );
  }

  /// Begins signing in to [name]: the page the user is to open, or null
  /// when it needs no sign-in.
  Future<Uri?> authenticate(String name) async {
    if (_closed) return null;
    final server = servers[name];
    final url = server?.urlIn(session.environment);
    if (server == null || url == null) return null;
    return oauth.begin(
      name,
      url,
      resourceMetadata: server.resourceMetadata,
      onSignedIn: (error) {
        if (error == null && !_closed) unawaited(connect(server));
      },
    );
  }

  /// Calls [tool] of [server] with [arguments].
  Future<Map<String, Object?>> callTool(
    McpServer server,
    String tool,
    Map<String, Object?> arguments, {
    String? toolUseId,
    CancelToken? cancel,
  }) async {
    final peer = server.peer;
    if (peer == null || !server.connected) {
      throw JsonRpcError('MCP server "${server.name}" is not connected');
    }
    try {
      return await peer.request(
        'tools/call',
        {
          'name': tool,
          'arguments': arguments,
          if (toolUseId != null) '_meta': {'claudecode/toolUseId': toolUseId},
        },
        _timeout(session.environment, 'MCP_TOOL_TIMEOUT', 300000),
        cancel,
      );
    } on McpUnauthorized catch (error) {
      server
        ..status = 'needs-auth'
        ..resourceMetadata = error.resourceMetadata;
      onToolsChanged?.call();
      rethrow;
    }
  }

  Future<Map<String, Object?>> readResource(
    McpServer server,
    String uri,
  ) async {
    final peer = server.peer;
    if (peer == null) {
      throw JsonRpcError('MCP server "${server.name}" is not connected');
    }
    return peer.request('resources/read', {
      'uri': uri,
    }, const Duration(seconds: 60));
  }

  Future<Map<String, Object?>> getPrompt(
    McpServer server,
    String prompt,
    Map<String, String> arguments,
  ) async {
    final peer = server.peer;
    if (peer == null) {
      throw JsonRpcError('MCP server "${server.name}" is not connected');
    }
    return peer.request('prompts/get', {
      'name': prompt,
      'arguments': arguments,
    }, const Duration(seconds: 60));
  }

  /// The server and tool [toolName] (`mcp__server__tool`) names.
  (McpServer, Map<String, Object?>)? find(String toolName) {
    for (final server in servers.values) {
      if (!server.connected) continue;
      for (final tool in server.tools) {
        if (mcpToolName(server.name, '${tool['name']}') == toolName) {
          return (server, tool);
        }
      }
    }
    return null;
  }

  Future<void> close({bool waitInFlight = true}) async {
    _closed = true;
    await Future.wait([
      for (final server in servers.values) _disconnect(server),
    ]);
    if (waitInFlight && _inFlightConnects.isNotEmpty) {
      await Future.wait(List.of(_inFlightConnects))
          .timeout(const Duration(seconds: 3), onTimeout: () => const []);
      await Future.wait([
        for (final server in servers.values) _disconnect(server),
      ]);
    }
  }

  /// What the servers say of themselves, for the system prompt.
  String? get instructions {
    final parts = [
      for (final server in servers.values)
        if (server.connected && server.instructions != null)
          '## ${server.name}\n${server.instructions}',
    ];
    return parts.isEmpty ? null : parts.join('\n\n');
  }
}

/// [content] (an MCP tool's result content) as the API's content blocks.
List<Map<String, Object?>> mcpContentBlocks(Object? content) {
  final blocks = <Map<String, Object?>>[];
  for (final raw in asList(content)) {
    final item = asMap(raw);
    switch (item['type']) {
      case 'text':
        blocks.add({'type': 'text', 'text': '${item['text'] ?? ''}'});
      case 'image':
        final mime = asString(item['mimeType']) ?? 'image/png';
        if (const {
          'image/png',
          'image/jpeg',
          'image/gif',
          'image/webp',
        }.contains(mime)) {
          blocks.add({
            'type': 'image',
            'source': {
              'type': 'base64',
              'media_type': mime,
              'data': '${item['data'] ?? ''}',
            },
          });
        } else {
          blocks.add({'type': 'text', 'text': '[Image of type $mime]'});
        }
      case 'resource':
        final resource = asMap(item['resource']);
        if (resource['text'] case final String text) {
          blocks.add({'type': 'text', 'text': text});
        } else {
          blocks.add({
            'type': 'text',
            'text':
                '[Resource ${resource['uri']} (${resource['mimeType'] ?? 'binary'})]',
          });
        }
      case 'resource_link':
        blocks.add({
          'type': 'text',
          'text': '[Resource link: ${item['name'] ?? ''} ${item['uri'] ?? ''}]',
        });
      case 'audio':
        blocks.add({
          'type': 'text',
          'text': '[Audio of type ${item['mimeType']}]',
        });
      default:
        blocks.add({'type': 'text', 'text': jsonEncode(item)});
    }
  }
  return blocks;
}
