import 'dart:async';

import 'package:bao_agent/bao_agent.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';

/// Result of discovering and registering a local session's MCP servers with
/// [DesktopMcpHub].
///
/// Local `stdio` MCP servers are registered on the shared background-isolate
/// [HostMcpHub] (returning [lease]), while non-stdio (`http`/`streamable-http`/
/// `sse`) servers are returned separately in [remoteServers] so callers can
/// preserve native OAuth / per-session HTTP semantics.
typedef LocalMcpSessionRegistration = ({
  HostMcpSessionLease? lease,
  Map<String, McpServer> remoteServers,
  Map<String, String> environment,
  Map<String, String> commandEnvironment,
  Set<String> projectDisabledServers,
  String oauthStoreFile,
});

/// Desktop singleton hosting a single shared background-isolate [HostMcpHub]
/// backed by a persistent schema cache under [DataDirectory.cacheDir].
///
/// All local stdio MCP sessions (`DartCoreTransport`, `PluginClaudeTransport`,
/// and external Claude Code CLI) share this single hub isolate so N concurrent
/// sessions spawn **0** processes when schema-cached and share pooled upstreams
/// on demand with 5-minute idle teardown and `WindowsChildJob` isolation.
abstract final class DesktopMcpHub {
  static HostMcpHub? _shared;

  /// Optional test factory to supply a custom [HostMcpHub] (e.g. short
  /// `idleTimeout` or isolated `schemaCacheFile`).
  @visibleForTesting
  static HostMcpHub Function()? hubFactory;

  /// File path of the persistent MCP schema cache on disk.
  static String get defaultSchemaCacheFile =>
      p.join(DataDirectory.current.cacheDir, 'mcp-schema-cache.json');

  static HostMcpHub _ensureShared() => _shared ??=
      hubFactory?.call() ?? HostMcpHub(schemaCacheFile: defaultSchemaCacheFile);

  /// Discovers configured MCP servers for a local session in [cwd] and
  /// registers any `stdio` servers on the shared [HostMcpHub].
  ///
  /// When zero `stdio` servers exist (after excluding [excludeServers]), no
  /// hub isolate is spawned and `lease` is `null`.
  static Future<LocalMcpSessionRegistration> registerLocalSession({
    required Map<String, String> environment,
    required String cwd,
    String? configDir,
    Map<String, Object?> flagSettings = const {},
    bool strictMcpConfig = false,
    Map<String, Map<String, Object?>> extraServers = const {},
    String extraScope = 'plugin',
    List<String> additionalRoots = const [],
    Set<String> excludeServers = const {},
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String>? deniedRules,
  }) async {
    final discovered = McpManager.discoverSessionServers(
      environment: environment,
      cwd: cwd,
      configDir: configDir,
      flagSettings: flagSettings,
      strictMcpConfig: strictMcpConfig,
      extraServers: extraServers,
      extraScope: extraScope,
      stdioOnly: true,
    );
    final stdioServers = <String, McpServer>{
      for (final MapEntry(:key, :value) in discovered.servers.entries)
        if (!excludeServers.contains(key)) key: value,
    };
    final remoteServers = <String, McpServer>{
      for (final MapEntry(:key, :value) in discovered.remoteServers.entries)
        if (!excludeServers.contains(key)) key: value,
    };
    if (stdioServers.isEmpty) {
      return (
        lease: null,
        remoteServers: remoteServers,
        environment: discovered.environment,
        commandEnvironment: discovered.commandEnvironment,
        projectDisabledServers: discovered.projectDisabledServers,
        oauthStoreFile: discovered.oauthStoreFile,
      );
    }
    final mergedDisabledServers = {
      ...McpBridge.disabledServersFromSettings(flagSettings),
      ...disabledServers,
    };
    final mergedDisabledTools = _mergeToolSets(
      McpBridge.disabledToolsFromSettings(flagSettings),
      disabledTools,
    );
    final mergedDeniedRules = {
      ...(deniedRules ?? McpBridge.deniedRulesFromSettings(flagSettings)),
    };
    final lease = await _ensureShared().registerSession(
      cwd: cwd,
      servers: stdioServers,
      environment: discovered.environment,
      commandEnvironment: discovered.commandEnvironment,
      roots: [cwd, ...additionalRoots],
      oauthStoreFile: discovered.oauthStoreFile,
      projectDisabledServers: discovered.projectDisabledServers,
      disabledServers: mergedDisabledServers,
      disabledTools: mergedDisabledTools,
      deniedRules: mergedDeniedRules,
    );
    return (
      lease: lease,
      remoteServers: remoteServers,
      environment: discovered.environment,
      commandEnvironment: discovered.commandEnvironment,
      projectDisabledServers: discovered.projectDisabledServers,
      oauthStoreFile: discovered.oauthStoreFile,
    );
  }

  /// Convenience helper for callers that only need the stdio [HostMcpSessionLease].
  static Future<HostMcpSessionLease?> registerStdioSession({
    required Map<String, String> environment,
    required String cwd,
    String? configDir,
    Map<String, Object?> flagSettings = const {},
    bool strictMcpConfig = false,
    Map<String, Map<String, Object?>> extraServers = const {},
    String extraScope = 'plugin',
    List<String> additionalRoots = const [],
    Set<String> excludeServers = const {},
    Set<String> disabledServers = const {},
    Map<String, Set<String>> disabledTools = const {},
    Set<String>? deniedRules,
  }) async => (await registerLocalSession(
    environment: environment,
    cwd: cwd,
    configDir: configDir,
    flagSettings: flagSettings,
    strictMcpConfig: strictMcpConfig,
    extraServers: extraServers,
    extraScope: extraScope,
    additionalRoots: additionalRoots,
    excludeServers: excludeServers,
    disabledServers: disabledServers,
    disabledTools: disabledTools,
    deniedRules: deniedRules,
  )).lease;

  /// Live pool counters for the shared hub (zeros when not yet started).
  static Future<McpPoolStats> sharedStats() async {
    final hub = _shared;
    if (hub == null) {
      return const McpPoolStats(
        sessionCount: 0,
        poolEntryCount: 0,
        liveUpstreamCount: 0,
        cachedSchemaCount: 0,
      );
    }
    return hub.stats();
  }

  /// Shuts down the shared hub isolate, closes its loopback server, and
  /// terminates every pooled child process tree. Safe to call repeatedly.
  static Future<void> disposeShared() async {
    final hub = _shared;
    _shared = null;
    if (hub != null) {
      await hub.close().catchError((Object _) {});
    }
  }

  static Map<String, Set<String>> _mergeToolSets(
    Map<String, Set<String>> a,
    Map<String, Set<String>> b,
  ) {
    final out = <String, Set<String>>{
      for (final MapEntry(:key, :value) in a.entries)
        key: Set<String>.of(value),
    };
    for (final MapEntry(:key, :value) in b.entries) {
      (out[key] ??= <String>{}).addAll(value);
    }
    return out;
  }
}
