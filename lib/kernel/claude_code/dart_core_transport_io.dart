import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:path/path.dart' as p;

import '../../bash_exe/bao_bash.dart';
import '../../mcp/host_mcp_hub_io.dart';
import '../../models/launch_environment.dart';
import '../../network/network_proxy_io.dart';
import '../../network/tls.dart';
import '../../platform/data_dir.dart';
import '../../scheduler/builtin_scheduler.dart';
import 'claude_code_transport.dart';
import 'claude_core_setting.dart';
import 'claude_environment.dart';
import 'core_ripgrep_io.dart';

/// A session on BaoCode's own core: package:bao_agent's engine in an
/// isolate of its own, speaking what the CLI speaks on its stdin and
/// stdout, started as [ClaudeLaunch] would start the CLI.
class DartCoreTransport
    implements ClaudeCodeTransport, ReportsPendingSessionId {
  DartCoreTransport._(
    this._agent, [
    this._mcpLease,
    this.pendingSessionId,
  ]) {
    _agent.messages.listen(
      _messages.add,
      onDone: () {
        _releaseMcpLease();
        if (_messages.isClosed) return;
        _messages
          ..add(ClaudeExit.message(0, _agent.errors.join('\n')))
          ..close();
      },
    );
  }

  final AgentIsolate _agent;
  HostMcpSessionLease? _mcpLease;

  @override
  final String? pendingSessionId;
  Future<void>? _pendingHubOp;
  bool _closed = false;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();

  void _releaseMcpLease() {
    _closed = true;
    final lease = _mcpLease;
    _mcpLease = null;
    if (lease != null) {
      unawaited(lease.dispose().catchError((Object _) {}));
    }
  }

  static Future<ClaudeCodeTransport> start(ClaudeLaunch launch) async {
    if (!Directory(launch.cwd).existsSync()) {
      throw ClaudeFolderGone(launch.cwd);
    }
    var options = await engineOptions(launch);
    HostMcpSessionLease? lease;
    try {
      lease = await DesktopMcpHub.registerStdioSession(
        environment: options.environment,
        cwd: options.cwd,
        configDir: options.configDir,
        flagSettings: options.flagSettings,
        strictMcpConfig: options.strictMcpConfig,
        additionalRoots: options.directories,
        excludeServers: options.sdkServers.toSet(),
        disabledServers: launch.switches.disabledServers,
        disabledTools: launch.switches.disabledTools,
        deniedRules: {
          ...McpBridge.deniedRulesFromSettings(options.flagSettings),
          ...launch.switches.denyRules,
        },
      );
    } on Object {
      // Non-fatal: fall back to direct per-session stdio MCP if hub fails.
      lease = null;
    }
    if (lease != null && lease.hubServerConfigs.isNotEmpty) {
      options = options.withHubMcpServers(lease.hubServerConfigs);
    }
    try {
      return DartCoreTransport._(
        await AgentIsolate.spawn(options),
        lease,
        options.resume == null ? options.sessionId : null,
      );
    } on Object catch (error) {
      if (lease != null) {
        unawaited(lease.dispose().catchError((Object _) {}));
      }
      throw ClaudeUnavailable(
        'The built-in Claude Code core could not start',
        detail: '$error',
      );
    }
  }

  /// [launch] as the engine's options: the environment the CLI would run
  /// in, its command line's flags as options.
  static Future<EngineOptions> engineOptions(ClaudeLaunch launch) async {
    final base = await ClaudeEnvironment.of();
    // The proxy as it is now: Clash may have been turned on since.
    final proxy = await NetworkProxy.instance.environment();
    final environment = <String, String>{...base, ...proxy};
    // A provider's session: none of the user's own model setup.
    if (launch.env != null) {
      for (final name in ClaudeModelVariables.inherited) {
        environment.remove(name);
      }
    }
    environment
      ..addAll(ClaudeLaunch.environmentFor(base))
      ..addAll(ClaudeEnvironment.stateDirectory(base));
    await CoreRipgrep.addTo(environment);
    // Its commands run in the shell Settings → General → Command Line
    // picks (Windows): BaoCode Bash where installed, unless another.
    environment.addAll(BaoBash.coreEnvironment());
    final resumed = launch.resume?.trim();
    final explicit = launch.sessionId?.trim();
    final hasResume = resumed != null && resumed.isNotEmpty;
    final effectiveSessionId = hasResume
        ? resumed
        : (explicit != null && explicit.isNotEmpty ? explicit : newUuid());
    environment.addAll(
      BuiltinScheduler.environmentOverlay(
        baseEnvironment: environment,
        sessionId: effectiveSessionId,
      ),
    );
    final instructions = launch.instructions;
    final customPrompt = launch.ownPrompt ? null : CoreSystemPrompt.current();
    final appendedParts = [
      ClaudeLaunch.appendedSystemPrompt,
      ?customPrompt?.appended,
      if (instructions != null && instructions.isNotEmpty) instructions,
    ];
    return EngineOptions(
      cwd: launch.cwd,
      resume: hasResume ? resumed : null,
      sessionId: hasResume ? null : effectiveSessionId,
      model: launch.model,
      permissionMode: launch.permissionMode,
      effort: launch.effort,
      thinkingDisplay: ClaudeLaunch.thinkingDisplay,
      autocompact: launch.autocompact,
      persist: launch.persist,
      directories: launch.directories,
      extraSkillDirs: () {
        final seen = <String>{};
        final out = <String>[];
        void add(String path) {
          if (seen.add(p.normalize(path))) out.add(path);
        }

        if (launch.skillsDirectory case final dir?) {
          add(p.join(dir, '.claude', 'skills'));
        }
        for (final dir in launch.extraSkillsDirectories) {
          add(p.join(dir, '.claude', 'skills'));
        }
        if (DataDirectory.current.existingBundledSkillsPath case final dir?) {
          add(dir);
        }
        return out;
      }(),
      flagSettings: launch.settings,
      sdkServers: launch.sdkServers,
      // The app's servers' tools offered as well; user servers are discovered
      // at runtime, so keep every MCP tool by its `mcp__` prefix when enabled.
      tools: switch (launch.tools) {
        final tools? => [
          ...tools,
          if (launch.userServers)
            'mcp__'
          else
            for (final server in launch.sdkServers) 'mcp__$server',
        ],
        null => null,
      },
      // Only the app's servers then, as the CLI's --strict-mcp-config.
      strictMcpConfig: launch.tools != null && !launch.userServers,
      canAsk: !launch.noQuestions,
      systemPrompt: launch.ownPrompt ? instructions ?? '' : null,
      coreSystemPrompt: customPrompt?.coreOverride,
      appendSystemPrompt: launch.ownPrompt ? null : appendedParts.join('\n\n'),
      environment: environment,
      // The machine's own certificates, as the app's requests trust them:
      // the core bundles Mozilla's roots alone.
      rootCertificates: pemCertificates(await systemCertificatesPem()),
    );
  }

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  @override
  void write(Map<String, Object?> message) {
    if (_closed) return;
    Future<void> Function()? preOp;
    if (_mcpLease case final lease?) {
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
          preOp = () => lease
              .updateFilters(
                deniedRules: hasPerms
                    ? McpBridge.deniedRulesFromSettings(settings)
                    : null,
                disabledServers: hasServers
                    ? McpBridge.disabledServersFromSettings(settings)
                    : (hasPerms ? const {} : null),
                disabledTools: hasTools
                    ? McpBridge.disabledToolsFromSettings(settings)
                    : (hasPerms ? const {} : null),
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
          when lease.hubServerConfigs.containsKey(serverName)) {
        preOp = () => lease
            .setProjectServerEnabled(serverName, enabled)
            .catchError((Object _) {});
      }
    }
    if (preOp == null && _pendingHubOp == null) {
      _agent.write(message);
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
            _agent.write(message);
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
    _releaseMcpLease();
    _agent.close();
  }

  @override
  Future<void> get exited => _agent.exited;
}
