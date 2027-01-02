// Claude Code of remote projects: run on their host, by its server, as the
// user set it up there (`~/.claude` there, its login, its sessions). A
// session on a provider of the user's takes the provider's key in its flag
// settings, which the server writes to a file only the user reads (in
// memory where the host has a place for it) and deletes as the process
// ends: never in a command line, never left on its disk. The model proxy,
// on this machine, is reached through a port forwarded from the host.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart'
    show
        HostMcpSessionLease,
        McpBridge,
        McpManager,
        McpServer,
        mcpNormalize,
        newUuid;
import 'package:bao_remote/claude.dart';
import 'package:bao_remote/client.dart';
import 'package:bao_remote/files.dart' show IdeFileNotFoundException;
import 'package:bao_remote/local.dart'
    show ClaudeEnvironment, ClaudeSettingsFile;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../bash_exe/bao_bash.dart';
import '../kernel/agent_kernel.dart';
import '../kernel/claude_code/claude_code_transport.dart';
import '../kernel/claude_code/claude_core_setting.dart';
import '../kernel/claude_code/claude_haiku.dart';
import '../kernel/claude_code/claude_storage_io.dart';
import '../kernel/claude_code/dart_core_transport.dart';
import '../kernel/claude_code/process_transport.dart';
import '../kernel/claude_code/process_transport_io.dart' show ProcessTransport;
import '../kernel/plugins/kernel_plugin_manager.dart' show KernelPluginManager;
import '../kernel/plugins/kernel_plugin_manager_io.dart'
    show IoKernelPluginManager;
import '../kernel/plugins/plugin_mcp_config.dart' show enabledPluginMcpServers;
import '../kernel/plugins/plugin_transport_factory_io.dart'
    show RemoteWorkspaceConfig, startPlugin, startPluginTransport;
import '../mcp/host_mcp_hub_io.dart';
import '../models/launch_environment.dart';
import '../models/model_providers.dart';
import '../network/network_proxy_io.dart';
import '../network/tls.dart' show nodeCertificatesEnvironment;
import '../platform/data_dir.dart' show DataDirectory;
import '../scheduler/builtin_scheduler.dart'
    show BuiltinScheduler, ScheduleEnvironmentVariables;
import 'local_tools.dart';
import 'remote_claude_install.dart';
import 'remote_host_settings.dart';
import 'remote_location.dart';
import 'remote_mcp_server.dart';
import 'remote_plugin_host.dart' show RemotePluginHost;
import 'remote_session_store.dart';
import 'remote_skills.dart';
import 'ssh_host.dart';
import 'port_forwards.dart';

/// What the user is told to run on the host when Claude Code could not be
/// installed there for them, as its install guidance says.
const remoteClaudeInstallCommand =
    'curl -fsSL https://claude.ai/install.sh | bash';

/// Why a remote session without an upstream model cannot fall back to
/// BaoCode's own core on [host].
String remoteClaudeNoModel(String host) =>
    'No model to run on ${RemoteLocation.hostName(host)}: BaoCode\'s own core '
    'runs on the upstreams of Settings → Models. Add one there, or switch '
    'this server\'s core to the Claude Code CLI in Settings → SSH.';

/// Claude Code where [launch]'s project is: on its host for a remote one.
/// BaoCode's own core only on an upstream's model ([ClaudeLaunch.env]):
/// never on what the machine's Claude Code setup names; always on one
/// only it runs on ([ClaudeLaunch.builtinCore]).
Future<ClaudeCodeTransport> startClaude(ClaudeLaunch launch) async {
  final host = RemoteLocation.hostOf(launch.cwd);
  if (host == null) {
    if (launch.pluginId != null) return startPlugin(launch);
    if (launch.builtinCore && launch.env != null) return startDartCore(launch);
    // On this machine: BaoCode's own core, unless the CLI is picked.
    return switch (ClaudeCore.current()) {
      ClaudeCore.builtin when launch.env == null => throw const ClaudeNoModel(
        ClaudeCore.noModel,
      ),
      ClaudeCore.builtin => startDartCore(launch),
      ClaudeCore.cli => _startCliWithMcpHub(launch),
    };
  }
  if (launch.pluginId case final pluginId?) {
    return _startRemotePlugin(host, pluginId, launch);
  }
  return RemoteClaudeTransport.start(SshHosts.instance[host], launch);
}

/// Builds the child environment for external Claude Code CLI MCP servers
/// hosted via [DesktopMcpHub], matching the proxy, system TLS root CA, bash,
/// entrypoint, and state-directory overrides applied by `ProcessTransport`.
@visibleForTesting
Future<Map<String, String>> buildCliMcpHubEnvironment(
  ClaudeLaunch launch, {
  String? sessionId,
  Map<String, String>? baseEnvironment,
  Map<String, String>? proxyEnvironment,
  Map<String, String>? certificatesEnvironment,
  Map<String, String>? bashEnvironment,
}) async {
  final base = baseEnvironment ?? await ClaudeEnvironment.of();
  final proxy = proxyEnvironment ?? await NetworkProxy.instance.environment();
  final certificates =
      certificatesEnvironment ?? await nodeCertificatesEnvironment(base);
  final bash =
      bashEnvironment ??
      BaoBash.cliEnvironment({...Platform.environment, ...base});
  final environment = <String, String>{
    if ((base['API_TIMEOUT_MS'] ?? '').isEmpty) 'API_TIMEOUT_MS': '360000',
    ...base,
    ...proxy,
    ...certificates,
    ...bash,
    if (launch.env != null)
      for (final name in ClaudeModelVariables.inherited) name: '',
    ...ClaudeLaunch.environmentFor(base),
    ...ClaudeEntrypoint.of(launch.env, base),
    ...ClaudeEnvironment.stateDirectory(base),
  };
  final resolvedSessionId = sessionId?.trim();
  if (resolvedSessionId == null || resolvedSessionId.isEmpty) {
    return environment;
  }
  return {
    ...environment,
    ...BuiltinScheduler.environmentOverlay(
      baseEnvironment: environment,
      sessionId: resolvedSessionId,
    ),
    ScheduleEnvironmentVariables.sessionId: resolvedSessionId,
    'CLAUDE_CODE_SESSION_ID': resolvedSessionId,
  };
}

/// Builds the `--mcp-config` `mcpServers` map for an external Claude CLI
/// session backed by [DesktopMcpHub].
///
/// Initially-disabled servers are deliberately kept in `--mcp-config` so the
/// user can re-enable them mid-session via `apply_flag_settings` without
/// restarting the CLI; runtime disable state is enforced by [lease] and
/// `launch.settings`.
@visibleForTesting
Map<String, Object?> buildCliMcpConfigServers({
  required Map<String, McpServer> remoteServers,
  required Map<String, Map<String, Object?>> hubServerConfigs,
  required List<String> sdkServers,
}) {
  final servers = <String, Object?>{};
  for (final MapEntry(:key, :value) in remoteServers.entries) {
    servers[key] = value.config;
  }
  for (final MapEntry(:key, :value) in hubServerConfigs.entries) {
    servers[key] = {
      'type': 'http',
      'url': value['url'],
      'headers': value['headers'],
    };
  }
  for (final name in sdkServers) {
    servers[name] = {'type': 'sdk', 'name': name};
  }
  return servers;
}

/// Wraps [inner] with Hub lease lifecycle, `apply_flag_settings` /
/// `mcp_toggle` / `mcp_reconnect` forwarding, and `mcp_status` sanitization.
@visibleForTesting
ClaudeCodeTransport wrapHubLeasedClaudeTransport(
  ClaudeCodeTransport inner,
  HostMcpSessionLease lease, [
  String? configPath,
  Set<String> projectDisabledServers = const {},
  Set<String> disabledServers = const {},
  Set<String> deniedRules = const {},
]) => _HubLeasedClaudeTransport(
  inner,
  lease,
  configPath,
  projectDisabledServers: projectDisabledServers,
  disabledServers: disabledServers,
  deniedRules: deniedRules,
);

Future<ClaudeCodeTransport> _startCliWithMcpHub(ClaudeLaunch launch) async {
  // Never use `--strict-mcp-config` to override an enterprise `managed-mcp.json`
  // whose policy schema cannot be cleanly enumerated.
  if (McpManager.hasUnsupportedManagedMcp()) {
    return startClaudeProcess(launch);
  }
  LocalMcpSessionRegistration? reg;
  final initialDisabledServers = {
    ...McpBridge.disabledServersFromSettings(launch.settings),
    ...launch.switches.disabledServers,
  };
  final initialDeniedRules = {
    ...McpBridge.deniedRulesFromSettings(launch.settings),
    ...launch.switches.denyRules,
  };
  final prepared = ProcessTransport.prepareScheduleLaunch(
    launch,
    schedulerAvailable: true,
  );
  final launchWithSession = prepared.launch;
  try {
    final merged = await buildCliMcpHubEnvironment(
      launchWithSession,
      sessionId: prepared.sessionId,
    );
    final strict = launch.tools != null && !launch.userServers;
    reg = await DesktopMcpHub.registerLocalSession(
      environment: merged,
      cwd: launch.cwd,
      flagSettings: launch.settings,
      strictMcpConfig: strict,
      extraServers: strict ? const {} : enabledPluginMcpServers(),
      additionalRoots: launch.directories,
      excludeServers: launch.sdkServers.toSet(),
      disabledServers: launch.switches.disabledServers,
      disabledTools: launch.switches.disabledTools,
      deniedRules: initialDeniedRules,
    );
  } on Object {
    reg = null;
  }
  final lease = reg?.lease;
  if (lease == null || lease.hubServerConfigs.isEmpty) {
    return startClaudeProcess(launchWithSession);
  }
  final servers = buildCliMcpConfigServers(
    remoteServers: reg!.remoteServers,
    hubServerConfigs: lease.hubServerConfigs,
    sdkServers: launch.sdkServers,
  );
  String? configPath;
  try {
    configPath = await ClaudeSettingsFile.write({'mcpServers': servers});
    final inner = await startClaudeProcess(
      launchWithSession.withMcpConfigFile(configPath),
    );
    return _HubLeasedClaudeTransport(
      inner,
      lease,
      configPath,
      projectDisabledServers: reg.projectDisabledServers,
      disabledServers: initialDisabledServers,
      deniedRules: initialDeniedRules,
    );
  } on Object {
    unawaited(lease.dispose().catchError((Object _) {}));
    if (configPath != null) {
      unawaited(
        ClaudeSettingsFile.delete(configPath).catchError((Object _) {}),
      );
    }
    rethrow;
  }
}

@visibleForTesting
ClaudeCodeTransport hubLeasedTransportForTest(
  ClaudeCodeTransport inner,
  HostMcpSessionLease lease, {
  String? configPath,
}) => _HubLeasedClaudeTransport(inner, lease, configPath);

class _HubLeasedClaudeTransport
    implements ClaudeCodeTransport, ReportsPendingSessionId {
  _HubLeasedClaudeTransport(
    this._inner,
    HostMcpSessionLease lease,
    this._configPath, {
    Set<String> projectDisabledServers = const {},
    Set<String> disabledServers = const {},
    Set<String> deniedRules = const {},
  }) : _lease = lease,
       _projectDisabledServers = Set<String>.of(projectDisabledServers),
       _disabledServers = Set<String>.of(disabledServers),
       _deniedRules = Set<String>.of(deniedRules),
       _hubServerUrls = {
         for (final MapEntry(:key, :value) in lease.hubServerConfigs.entries)
           key: value['url'] is String ? value['url']! as String : '',
       } {
    _messages = _inner.messages
        .where((msg) => !_consumeInternalResponse(msg))
        .map(_sanitizeMessage);
    unawaited(_inner.exited.whenComplete(_cleanup));
  }

  final ClaudeCodeTransport _inner;

  @override
  String? get pendingSessionId => switch (_inner) {
    final ReportsPendingSessionId source => source.pendingSessionId,
    _ => null,
  };
  final Map<String, String> _hubServerUrls;
  final Set<String> _projectDisabledServers;
  Set<String> _disabledServers;
  Set<String> _deniedRules;
  final Set<String> _internalRequestIds = {};
  int _internalReqSeq = 0;
  late final Stream<Map<String, Object?>> _messages;
  HostMcpSessionLease? _lease;
  String? _configPath;
  Future<void>? _pendingHubOp;
  bool _closed = false;

  bool _isHubServerDisabled(String name) {
    if (_projectDisabledServers.contains(name)) return true;
    if (_disabledServers.contains(name)) return true;
    final norm = mcpNormalize(name);
    if (_disabledServers.contains(norm)) return true;
    return _deniedRules.contains('mcp__$norm');
  }

  bool _consumeInternalResponse(Map<String, Object?> message) {
    if (message['type'] != 'control_response') return false;
    final response = message['response'];
    if (response is! Map) return false;
    final reqId = response['request_id'];
    return reqId is String && _internalRequestIds.remove(reqId);
  }

  void _cleanup() {
    _closed = true;
    _internalRequestIds.clear();
    final lease = _lease;
    _lease = null;
    if (lease != null) {
      unawaited(lease.dispose().catchError((Object _) {}));
    }
    final path = _configPath;
    _configPath = null;
    if (path != null) {
      unawaited(ClaudeSettingsFile.delete(path).catchError((Object _) {}));
    }
  }

  String _redactHub(String text, {String? serverName}) {
    var out = McpManager.redactHubText(
      text,
      hubUrl: serverName == null ? null : _hubServerUrls[serverName],
    );
    for (final url in _hubServerUrls.values) {
      if (url.isNotEmpty) {
        out = McpManager.redactHubText(out, hubUrl: url);
      }
    }
    return out;
  }

  Map<String, Object?> _sanitizeMessage(Map<String, Object?> message) {
    if (message['type'] != 'control_response') return message;
    final response = message['response'];
    if (response is! Map) return message;
    var responseChanged = false;
    final nextResponse = Map<Object?, Object?>.of(response);
    if (response['error'] case final String err) {
      final safe = _redactHub(err);
      if (safe != err) {
        nextResponse['error'] = safe;
        responseChanged = true;
      }
    }
    final payload = response['response'];
    if (payload is Map && payload['mcpServers'] is List) {
      final rawServers = payload['mcpServers']! as List;
      final sanitizedServers = <Object?>[];
      var serversChanged = false;
      for (final item in rawServers) {
        if (item is! Map) {
          sanitizedServers.add(item);
          continue;
        }
        final entry = Map<Object?, Object?>.of(item);
        final name = entry['name'] is String ? entry['name']! as String : null;
        final isHub = name != null && _hubServerUrls.containsKey(name);
        if (isHub) {
          entry['config'] = const <String, Object?>{'type': 'stdio'};
          serversChanged = true;
          if (_isHubServerDisabled(name)) {
            // CLI attempts `initialize` on `--mcp-config` entries at startup;
            // the hub refuses disabled servers without spawning any process.
            // Present them cleanly as `disabled` instead of a red `failed`.
            entry['status'] = 'disabled';
            entry.remove('error');
            entry['tools'] = const <Object?>[];
          }
        }
        if (entry['error'] case final String err) {
          final safe = _redactHub(err, serverName: isHub ? name : null);
          if (safe != err) {
            entry['error'] = safe;
            serversChanged = true;
          }
        }
        sanitizedServers.add(
          serversChanged
              ? {
                  for (final MapEntry(:key, :value) in entry.entries)
                    if (key is String) key: value,
                }
              : item,
        );
      }
      if (serversChanged) {
        nextResponse['response'] = {
          for (final MapEntry(:key, :value) in payload.entries)
            if (key is String) key: value,
          'mcpServers': sanitizedServers,
        };
        responseChanged = true;
      }
    }
    if (!responseChanged) return message;
    return {
      ...message,
      'response': {
        for (final MapEntry(:key, :value) in nextResponse.entries)
          if (key is String) key: value,
      },
    };
  }

  @override
  Stream<Map<String, Object?>> get messages => _messages;

  @override
  void write(Map<String, Object?> message) {
    if (_closed) return;
    Future<void> Function()? preOp;
    var postReconnectServers = const <String>[];
    if (_lease case final lease?) {
      if (message case {
        'type': 'control_request',
        'request': {
          'subtype': 'apply_flag_settings',
          'settings': final Map<Object?, Object?> rawSettings,
        },
      }) {
        final settings = <String, Object?>{
          for (final MapEntry(:key, :value) in rawSettings.entries)
            if (key is String) key: value,
        };
        final hasPerms = settings.containsKey('permissions');
        final hasServers = settings.containsKey(McpBridge.disabledServersKey);
        final hasTools = settings.containsKey(McpBridge.disabledToolsKey);
        if (hasPerms || hasServers || hasTools) {
          final previouslyDisabled = {
            for (final name in _hubServerUrls.keys)
              if (_isHubServerDisabled(name)) name,
          };
          final nextDenied = hasPerms
              ? McpBridge.deniedRulesFromSettings(settings)
              : null;
          final nextDisabledServers = hasServers
              ? McpBridge.disabledServersFromSettings(settings)
              : (hasPerms ? const <String>{} : null);
          final nextDisabledTools = hasTools
              ? McpBridge.disabledToolsFromSettings(settings)
              : (hasPerms ? const <String, Set<String>>{} : null);
          if (nextDenied != null) _deniedRules = Set<String>.of(nextDenied);
          if (nextDisabledServers != null) {
            _disabledServers = Set<String>.of(nextDisabledServers);
          }
          postReconnectServers = [
            for (final name in previouslyDisabled)
              if (!_isHubServerDisabled(name)) name,
          ];
          preOp = () => lease
              .updateFilters(
                deniedRules: nextDenied,
                disabledServers: nextDisabledServers,
                disabledTools: nextDisabledTools,
              )
              .catchError((Object _) {});
        }
      } else if (message
          case {
            'type': 'control_request',
            'request': {
              'subtype': 'mcp_toggle',
              'serverName': final String serverName,
              'enabled': final bool enabled,
            },
          }
          when _hubServerUrls.containsKey(serverName)) {
        if (enabled) {
          _projectDisabledServers.remove(serverName);
        } else {
          _projectDisabledServers.add(serverName);
        }
        preOp = () => lease
            .setProjectServerEnabled(serverName, enabled)
            .catchError((Object _) {});
      } else if (message
          case {
            'type': 'control_request',
            'request': {
              'subtype': 'mcp_reconnect',
              'serverName': final String serverName,
            },
          }
          when _hubServerUrls.containsKey(serverName)) {
        preOp = () => lease.reconnect(serverName).catchError((Object _) {});
      }
    }
    if (preOp == null &&
        postReconnectServers.isEmpty &&
        _pendingHubOp == null) {
      _inner.write(message);
      return;
    }
    final previous = _pendingHubOp;
    late final Future<void> run;
    run =
        () async {
          if (previous != null) {
            await previous.catchError((Object _) {});
          }
          if (preOp != null && !_closed) {
            await preOp();
          }
          if (!_closed) {
            _inner.write(message);
            // Re-enable transitions do not cause the external CLI to
            // auto-reconnect a server that was rejected while disabled;
            // issue an internal `mcp_reconnect` so its tools load right away.
            for (final serverName in postReconnectServers) {
              if (_closed) break;
              final reqId = '_baocode_hub_reconnect_${++_internalReqSeq}';
              _internalRequestIds.add(reqId);
              _inner.write({
                'type': 'control_request',
                'request_id': reqId,
                'request': {
                  'subtype': 'mcp_reconnect',
                  'serverName': serverName,
                },
              });
            }
          }
        }().whenComplete(() {
          if (identical(_pendingHubOp, run)) {
            _pendingHubOp = null;
          }
        });
    _pendingHubOp = run;
  }

  @override
  void close() {
    _cleanup();
    _inner.close();
  }

  @override
  Future<void> get exited => _inner.exited;
}

Future<String> _remoteWorkspaceScratchDir(String host, String remoteCwd) async {
  final manager = KernelPluginManager.current;
  final handoffDir = manager is IoKernelPluginManager
      ? manager.handoffDir
      : null;
  final base = handoffDir != null && handoffDir.isNotEmpty
      ? p.dirname(handoffDir)
      : DataDirectory.current.path;
  final digest = crypto.sha256
      .convert(utf8.encode('$host\x00$remoteCwd'))
      .toString()
      .substring(0, 24);
  final dir = Directory(p.join(base, 'remote-workspaces', digest));
  await dir.create(recursive: true);
  return dir.path;
}

Future<ClaudeCodeTransport> _startRemotePlugin(
  String host,
  String pluginId,
  ClaudeLaunch launch,
) async {
  final remoteCwd = RemoteLocation.pathOf(launch.cwd);
  final bridge = KernelPluginManager.current?.remoteBridge;
  final pluginHost = bridge is RemotePluginHost
      ? bridge
      : RemotePluginHost.instance;
  final sshHost = pluginHost.hostFor(host);
  final client = sshHost.client ?? await _clientOf(sshHost);

  var skillsRoot = launch.skillsDirectory;
  if (skillsRoot == null && RemoteSkillsSetting.current()) {
    try {
      skillsRoot = await RemoteSkills.stageFor(client);
    } on Object {
      // Best-effort remote skill staging; do not block plugin start.
    }
  }

  final resumed = launch.resume?.trim();
  final explicit = launch.sessionId?.trim();
  final hasResume = resumed != null && resumed.isNotEmpty;
  final sessionId = hasResume
      ? resumed
      : (explicit != null && explicit.isNotEmpty ? explicit : newUuid());
  final scratchDir = await _remoteWorkspaceScratchDir(host, remoteCwd);
  final store = await RemoteSessionStore.open(
    client: client,
    remoteCwd: remoteCwd,
    sessionId: sessionId,
    persist: launch.persist,
  );

  final extraDirectories = [
    for (final dir in launch.directories)
      if (RemoteLocation.hostOf(dir) == host)
        RemoteLocation.pathOf(dir)
      else if (!RemoteLocation.isRemote(dir))
        dir,
  ];
  final hello = client.hello ?? sshHost.hello;
  final isWin = hello?.platform.os == 'win';
  final dropsFolder = isWin
      ? (hello != null && hello.home.isNotEmpty
            ? p.windows.join(
                hello.home,
                'AppData',
                'Local',
                'Temp',
                'baocode-drops',
              )
            : r'%USERPROFILE%\AppData\Local\Temp\baocode-drops')
      : '/tmp/baocode-drops';
  final localToolsEnabled = LocalTools.hostOffered(launch.cwd) != null;
  final mcpServer = RemoteMcpServer(
    host: host,
    remoteCwd: remoteCwd,
    sessionId: sessionId,
    client: client,
    extraDirectories: extraDirectories,
    localToolsEnabled: localToolsEnabled,
    dropsFolder: dropsFolder,
  );
  if (isWin) {
    // Give fast cached Windows shell resolution a brief window so
    // `Shell.baoBashNote` / `Shell.powershellNote` is included in the initial
    // instructions without blocking startup on a slow network download.
    try {
      await mcpServer.ensureRemoteBash().timeout(
        const Duration(milliseconds: 150),
        onTimeout: () {},
      );
    } on Object {
      // ensureRemoteBash handles errors internally; never block plugin start.
    }
  }
  final remoteInstructions = mcpServer.serverInstructions;
  final existingInstructions = launch.instructions?.trim();
  final mergedInstructions =
      existingInstructions == null || existingInstructions.isEmpty
      ? remoteInstructions
      : '$existingInstructions\n\n$remoteInstructions';

  // Run the plugin process locally against an empty isolated scratch directory
  // with local built-in tools suppressed (`tools: const []`). Preserve the
  // caller's effective `userServers` intent (`true` when `launch.tools` was
  // unset) so remote user MCP servers remain enabled; `createSessionBridge`
  // also derives `strict` from the original `launch`.
  final localLaunch = ClaudeLaunch(
    cwd: scratchDir,
    resume: hasResume ? resumed : null,
    sessionId: hasResume ? null : sessionId,
    model: launch.model,
    permissionMode: launch.permissionMode,
    effort: launch.effort,
    thinking: launch.thinking,
    autocompact: launch.autocompact,
    autoModeDuringPlan: launch.autoModeDuringPlan,
    attribution: launch.attribution,
    persist: launch.persist,
    env: launch.env,
    builtinCore: launch.builtinCore,
    pluginId: launch.pluginId,
    settingsPath: launch.settingsPath,
    promptPath: launch.promptPath,
    directories: const [],
    skillsDirectory: skillsRoot,
    folderInstructions: launch.folderInstructions,
    readable: const [],
    instructions: mergedInstructions,
    ownPrompt: launch.ownPrompt,
    approvesAll: launch.approvesAll,
    noQuestions: launch.noQuestions,
    models: launch.models,
    additionalModels: launch.additionalModels,
    sdkServers: launch.sdkServers,
    tools: const [],
    userServers: launch.tools == null ? true : launch.userServers,
    allowed: launch.allowed,
    disallowedTools: launch.disallowedTools,
    switches: launch.switches,
  );

  final sessionBridge = pluginHost.createSessionBridge(
    host,
    launch,
    sessionId: sessionId,
    briefLaunch: localLaunch,
    extraExcludeServers: const [RemoteMcpServer.serverName],
    forwardMcpLoopback: true,
  );

  Future<void>? cleaningUp;
  Future<void> cleanup() => cleaningUp ??= () async {
    try {
      await store
          .flush()
          .timeout(const Duration(seconds: 2))
          .catchError((Object _) {});
    } finally {
      await Future.wait([
        mcpServer.close().catchError((Object _) {}),
        sessionBridge.close().catchError((Object _) {}),
      ]);
    }
  }();

  final ClaudeCodeTransport transport;
  try {
    transport = await startPluginTransport(
      pluginId,
      localLaunch,
      remoteHost: null,
      store: store,
      remoteWorkspace: RemoteWorkspaceConfig(
        host: host,
        remoteCwd: remoteCwd,
        serverName: RemoteMcpServer.serverName,
        attachMcp: mcpServer.attach,
        briefLoader: sessionBridge.loadBrief,
        mcpServersLoader: sessionBridge.loadMcpServers,
        onFlagSettingsChanged: sessionBridge.onFlagSettingsChanged,
        handoffWriter: sessionBridge.writeHandoff,
        flushStore: store.flush,
        onCancel: mcpServer.cancelActive,
        onClose: cleanup,
      ),
    );
  } on Object {
    await cleanup();
    rethrow;
  }

  unawaited(transport.exited.whenComplete(cleanup));
  return transport;
}

/// What runs Claude Code on [host]: as its server saved in the app says,
/// else as kept for the host ([RemoteHostSettings.core], e.g. one of
/// `~/.ssh/config`), defaulting to [SshCore.auto] (the CLI where it has
/// one, else BaoCode's own core: the CLI never installed).
SshCore remoteCoreOf(String host) =>
    SshHosts.instance.savedServers()[host]?.core ??
    RemoteHostSettings.instance.core(host);

/// Starts Claude Code on [host] with [start], given the core to run
/// ([RemoteClient.startClaude]'s `core`: `builtin`, or null for the CLI; a
/// server of before runs the CLI), as [remoteCoreOf] says. [model]: whether
/// it runs on an upstream's model, which BaoCode's own core needs; without
/// one, the CLI where the host has it. Where the CLI is picked and the
/// host has none, it is installed there when [install], as VS Code's
/// extension sets itself up; automatic installs nothing: without the CLI
/// there nor an upstream, a model is asked for. [builtin]: BaoCode's own
/// core whatever is picked, on an upstream only it runs on.
Future<RemoteProcess> startRemoteCore(
  SshHost host, {
  required bool model,
  bool builtin = false,
  bool install = true,
  bool hasUpstreams = false,
  required Future<RemoteProcess> Function(String? core) start,
}) async {
  if (builtin && model) return start('builtin');
  Future<RemoteProcess> cli() async {
    try {
      return await start(null);
    } on ClaudeNotInstalled {
      if (!install) rethrow;
      await installRemoteClaude(host);
      return start(null);
    }
  }

  switch (remoteCoreOf(host.host)) {
    case SshCore.builtin:
      if (!model) throw ClaudeNoModel(remoteClaudeNoModel(host.host));
      return start('builtin');
    case SshCore.cli:
      return cli();
    case SshCore.auto:
      try {
        return await start(null);
      } on ClaudeNotInstalled {
        if (!model) {
          if (hasUpstreams) rethrow;
          throw ClaudeNoModel(remoteClaudeNoModel(host.host));
        }
        return start('builtin');
      }
  }
}

/// [executable] refused an option BaoCode starts it with, where [cwd]'s
/// project is: whether another, newer, may be started instead. On this
/// machine only: a remote host's is updated there.
Future<bool> rejectTooOldClaude(String cwd, String executable) async {
  if (RemoteLocation.hostOf(cwd) != null) return false;
  return rejectTooOldClaudeProcess(executable);
}

/// [session]'s conversation, read where it was kept.
Future<List<Map<String, Object?>>> readClaudeHistory(
  SessionRecord session,
) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host == null || path == null) return ClaudeStorage.read(session);
  final client = await SshHosts.instance[host].ready;
  return client.claudeHistory(path);
}

/// Some of [session]'s conversation, read where it was kept (see
/// ClaudeSessions.readPage): only that comes from a remote project's host.
Future<ClaudeHistoryPage> readClaudeHistoryPage(
  SessionRecord session, {
  required int turns,
  String? before,
  String? until,
}) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host == null || path == null) {
    return ClaudeStorage.readPage(
      session,
      turns: turns,
      before: before,
      until: until,
    );
  }
  final client = await SshHosts.instance[host].ready;
  return client.claudeHistoryPage(path, turns: turns, before: before);
}

/// Searches unloaded earlier turns of [session] before [before] using the
/// persisted turn index (local sessions).
Future<List<IndexedTurnHit>> searchClaudeEarlierHistory(
  SessionRecord session,
  String patternSource, {
  required bool caseSensitive,
  String? before,
}) async {
  final host = RemoteLocation.hostOf(session.cwd);
  final path = session.path;
  if (host != null || path == null) return const [];
  return ClaudeStorage.searchEarlier(
    session,
    patternSource,
    caseSensitive: caseSensitive,
    before: before,
  );
}

/// What the session [id], run in [cwd], kept of its goal, read where it
/// was kept (see ClaudeSessions.goal).
Future<List<Map<String, Object?>>> readClaudeGoal(String cwd, String id) async {
  final host = RemoteLocation.hostOf(cwd);
  if (host == null) return const ClaudeStorage().goal(id);
  final client = await SshHosts.instance[host].ready;
  return client.claudeGoal(id);
}

/// Copies the session [id], run in [cwd], into a new one, [into], where
/// it was kept (see ClaudeSessions.fork): its file there.
Future<String> forkClaudeSession(
  String cwd,
  String id,
  String into, {
  String? before,
  String? title,
}) async {
  final host = RemoteLocation.hostOf(cwd);
  if (host == null) {
    return const ClaudeStorage().fork(id, into, before: before, title: title);
  }
  final client = await SshHosts.instance[host].ready;
  final forked = await client.claudeFork(
    id,
    into,
    before: before,
    title: title,
  );
  ClaudeCatalog._hostOf[into] = host;
  return forked;
}

/// The setting that keeps Claude Code from asking for the plan usage, as
/// it runs where [cwd] is.
Future<String?> claudeUsageOffByAt(String? cwd) async {
  final host = cwd == null ? null : RemoteLocation.hostOf(cwd);
  if (host == null) return claudeUsageOffBy();
  try {
    final client = await SshHosts.instance[host].ready;
    return await client.claudeUsageOffBy();
  } on Object {
    return null;
  }
}

/// Claude Code's sessions: this machine's, and those of a remote project's
/// host, listed as that project's (their folders as locations).
class ClaudeCatalog implements SessionCatalog, MovesSessions, DeletesSessionIn {
  const ClaudeCatalog({
    this.local = const ClaudeStorage(),
    @visibleForTesting this.clientFor,
  });

  final ClaudeStorage local;

  @visibleForTesting
  final Future<RemoteClient> Function(String host)? clientFor;

  /// This machine's alone: a remote project is not moved.
  @override
  Future<int> moveSessions(String from, String to) {
    if (RemoteLocation.isRemote(from) || RemoteLocation.isRemote(to)) {
      throw UnsupportedError('Sessions are only moved on this machine');
    }
    return local.moveSessions(from, to);
  }

  /// The host each remote session listed was found on, to delete it there.
  static final Map<String, String> _hostOf = {};

  @override
  Future<List<ProjectRecord>> projects() => local.projects();

  @override
  Future<List<SessionRecord>> sessionsIn(String cwd) async {
    final host = RemoteLocation.hostOf(cwd);
    if (host == null) return local.sessionsIn(cwd);
    final client =
        await (clientFor?.call(host) ?? SshHosts.instance[host].ready);
    final path = RemoteLocation.pathOf(cwd);
    final realFuture = _remoteRealPath(client, path);
    final projects = await client.claudeProjects();
    final sessions = ClaudeStorage.sessionsFor(
      projects,
      path: path,
      realPath: await realFuture,
      cwd: RemoteLocation.of(host, path),
      paths: RemoteLocation.pathsOf(cwd),
    );
    for (final session in sessions) {
      _hostOf[session.id] = host;
    }
    return sessions;
  }

  static Future<String?> _remoteRealPath(
    RemoteClient client,
    String path,
  ) async {
    try {
      return await client.realPath(path);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> delete(String id) => _delete(id, host: _hostOf[id]);

  @override
  Future<void> deleteIn(String id, String cwd) =>
      _delete(id, host: RemoteLocation.hostOf(cwd) ?? _hostOf[id]);

  Future<void> _delete(String id, {String? host}) async {
    if (host == null) return local.delete(id);
    final client =
        await (clientFor?.call(host) ?? SshHosts.instance[host].ready);
    final linked = await client.claudeDelete(id);
    _hostOf.remove(id);
    if (linked.isEmpty) return;
    final manager = KernelPluginManager.current;
    if (manager == null) return;
    await ClaudeStorage.forgetLinkedPlugins(manager, id, linked, cwd: null);
  }
}

/// [env] as it is to be on [client]'s host: a model proxy of this machine
/// (`ANTHROPIC_BASE_URL` on the loopback) reached through a port of the
/// host forwarded here.
Future<Map<String, String>?> remoteModelEnvironment(
  RemoteClient client,
  Map<String, String>? env,
) async {
  final base = env?[ClaudeModelVariables.baseUrl];
  if (env == null || base == null) return env;
  final uri = Uri.tryParse(base);
  if (uri == null ||
      !const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
      !uri.hasPort) {
    return env;
  }
  final forwards = _forwards[client] ??= {};
  final forward = await (forwards[uri.port] ??= client.forward(uri.port));
  return {
    ...env,
    ClaudeModelVariables.baseUrl: uri
        .replace(host: '127.0.0.1', port: forward.remotePort)
        .toString(),
  };
}

/// The ports forwarded for each connection, one per port here.
final Expando<Map<int, Future<RemoteForward>>> _forwards = Expando();

/// The host's connection, or Claude Code unavailable saying why not.
Future<RemoteClient> _clientOf(SshHost host) async {
  try {
    return await host.ready;
  } on SshConnectException catch (error) {
    throw ClaudeUnavailable(
      'Could not connect to ${RemoteLocation.hostName(host.host)}: ${error.message}',
      detail: error.detail,
    );
  } on Object catch (error) {
    throw ClaudeUnavailable(
      'Could not connect to ${RemoteLocation.hostName(host.host)}',
      detail: '$error',
    );
  }
}

/// One question to Claude Haiku on [host] (see askClaudeHaiku): its flag
/// settings, with a provider's key, given to the server to write to a file
/// only the user reads there.
Future<String> askRemoteHaiku(
  SshHost host,
  String system,
  String prompt, {
  Future<void>? cancel,
  String? model,
  Map<String, String>? env,
}) async {
  final RemoteClient client;
  final RemoteProcess process;
  try {
    client = await host.ready;
    final remoteEnv = await remoteModelEnvironment(client, env);
    process = await startRemoteCore(
      host,
      model: remoteEnv != null,
      install: false,
      start: (core) => client.startClaude(
        cwd: client.hello?.home ?? '/',
        arguments: claudeHaikuArguments(system, model: model),
        settings: {
          'attribution': const {'commit': '', 'pr': ''},
          'env': ?remoteEnv,
        },
        cleared: [if (remoteEnv != null) ...ClaudeModelVariables.inherited],
        core: core,
      ),
    );
  } on Object catch (error) {
    throw ClaudeHaikuException(
      'Claude Code on ${RemoteLocation.hostName(host.host)}: $error',
    );
  }
  var cancelled = false;
  unawaited(
    cancel?.then((_) {
      cancelled = true;
      process.kill();
    }),
  );
  final stdout = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final stderr = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  process.write(utf8.encode(prompt));
  unawaited(process.closeStdin());
  final code = await process.exitCode.timeout(
    const Duration(minutes: 2),
    onTimeout: () {
      process.kill(force: true);
      throw const ClaudeHaikuException('Claude Code took too long to answer.');
    },
  );
  if (cancelled) throw const ClaudeHaikuCancelled();
  return claudeHaikuAnswer(await stdout, await stderr, code);
}

/// Claude Code on a remote host, over its server: the same lines as a
/// local process's ([ProcessTransport]).
class RemoteClaudeTransport
    implements ClaudeCodeTransport, ReportsPendingSessionId {
  RemoteClaudeTransport._(this._process, {this.pendingSessionId}) {
    _live.add(this);
    _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          _line,
          onError: (Object e) => _stderrLine('$e'),
          onDone: _stdoutDone,
        );
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_stderrLine, onError: (Object e) => _stderrLine('$e'));
    unawaited(_process.exitCode.then(_exited));
  }

  /// A transport over [process], e.g. a fake under test.
  factory RemoteClaudeTransport.forProcess(
    RemoteProcess process, {
    String? pendingSessionId,
  }) => RemoteClaudeTransport._(process, pendingSessionId: pendingSessionId);

  /// Those running, for the quit confirmation's count and to end them.
  static final Set<RemoteClaudeTransport> _live = {};

  static int get running => _live.length;

  /// Ends them all: for when the app quits.
  static Future<void> stopAll() async {
    final live = [..._live];
    for (final transport in live) {
      transport.close();
    }
    await Future.wait([
      for (final transport in live)
        transport.exited.timeout(
          const Duration(seconds: 3),
          onTimeout: () => transport._process.kill(force: true),
        ),
    ]);
  }

  static Future<ClaudeCodeTransport> start(
    SshHost host,
    ClaudeLaunch launch,
  ) async {
    if (launch.pluginId case final pluginId?) {
      return _startRemotePlugin(host.host, pluginId, launch);
    }
    final client = await _clientOf(host);
    final cwd = RemoteLocation.pathOf(launch.cwd);
    final env = await remoteModelEnvironment(client, launch.env);
    final skillsRoot = await RemoteSkills.stageFor(client);
    final started = launch.copyWith(
      cwd: cwd,
      env: env,
      skillsDirectory: skillsRoot,
    );
    final forwarded = await PortForwards.instance.remoteEnvironment(host.host);
    try {
      final process = await startRemoteCore(
        host,
        model: env != null,
        builtin: launch.builtinCore,
        hasUpstreams: ModelProviders.current.enabled.isNotEmpty,
        start: (core) => client.startClaude(
          cwd: cwd,
          // A key in its flag settings: written to a file there instead.
          arguments: started.hasSecrets
              ? started.argumentsWithoutSettings
              : started.arguments,
          settings: started.hasSecrets ? started.settings : null,
          cleared: [if (env != null) ...ClaudeModelVariables.inherited],
          environment: {
            ...ClaudeLaunch.environment,
            ...ClaudeEntrypoint.of(env),
            ...forwarded,
          },
          core: core,
        ),
      );
      final resumed = started.resume?.trim();
      final explicit = started.sessionId?.trim();
      final hasResume = resumed != null && resumed.isNotEmpty;
      return RemoteClaudeTransport._(
        process,
        pendingSessionId: !hasResume && explicit != null && explicit.isNotEmpty
            ? explicit
            : null,
      );
    } on ClaudeDownloadFailed catch (error) {
      throw ClaudeUnavailable(
        'Claude Code could not be installed on '
        '${RemoteLocation.hostName(host.host)}',
        detail:
            '${error.message}${error.detail == null ? '' : ': ${error.detail}'}'
            '\n\nInstall it there, in a terminal of the project:\n'
            '$remoteClaudeInstallCommand',
      );
    } on ClaudeNoModel {
      // The app asks for a model to set up: not the host's to say.
      rethrow;
    } on ClaudeNotInstalled catch (error) {
      throw ClaudeUnavailable(
        'Claude Code is not installed on ${RemoteLocation.hostName(host.host)}',
        detail:
            '${error.detail ?? error.message}\n\nInstall it there, in a '
            'terminal of the project:\n$remoteClaudeInstallCommand\n\n'
            'Or switch this server\'s core to Claude Code CLI in '
            'Settings → SSH to have BaoCode install it automatically.',
      );
    } on ClaudeUnavailable catch (error) {
      throw ClaudeUnavailable(
        '${error.message} (on ${RemoteLocation.hostName(host.host)})',
        detail: error.detail,
      );
    } on IdeFileNotFoundException {
      throw ClaudeFolderGone(cwd);
    } on RpcClosed {
      throw ClaudeUnavailable(
        'The connection to ${RemoteLocation.hostName(host.host)} was lost',
      );
    }
  }

  final RemoteProcess _process;

  @override
  final String? pendingSessionId;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();
  final List<String> _stderr = [];
  int? _exitCode;
  bool _stdoutClosed = false;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) _messages.add(decoded);
    } on FormatException {
      _stderrLine(line);
    }
  }

  void _stderrLine(String line) {
    _stderr.add(line);
    if (_stderr.length > 30) _stderr.removeAt(0);
  }

  void _stdoutDone() {
    _stdoutClosed = true;
    _finish();
  }

  void _exited(int code) {
    _exitCode = code;
    _live.remove(this);
    if (code == RemoteProcess.lostExitCode) {
      _stderrLine('The connection to the remote host was lost.');
      _stdoutClosed = true;
    }
    _finish();
  }

  void _finish() {
    final code = _exitCode;
    if (code == null || !_stdoutClosed || _messages.isClosed) return;
    _messages
      ..add(ClaudeExit.message(code, _stderr.join('\n')))
      ..close();
  }

  @override
  void write(Map<String, Object?> message) {
    if (_exitCode != null) return;
    _process.write(utf8.encode('${jsonEncode(message)}\n'));
  }

  @override
  Future<void> get exited => _process.exitCode.then((_) {});

  @override
  void close() {
    if (_exitCode != null) return;
    unawaited(_process.closeStdin());
    _process.kill();
  }
}
