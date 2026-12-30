import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:path/path.dart' as p;

import '../../bash_exe/bao_bash.dart';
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
class DartCoreTransport implements ClaudeCodeTransport {
  DartCoreTransport._(this._agent) {
    _agent.messages.listen(
      _messages.add,
      onDone: () {
        if (_messages.isClosed) return;
        _messages
          ..add(ClaudeExit.message(0, _agent.errors.join('\n')))
          ..close();
      },
    );
  }

  final AgentIsolate _agent;
  final StreamController<Map<String, Object?>> _messages =
      StreamController.broadcast();

  static Future<ClaudeCodeTransport> start(ClaudeLaunch launch) async {
    if (!Directory(launch.cwd).existsSync()) {
      throw ClaudeFolderGone(launch.cwd);
    }
    final options = await engineOptions(launch);
    try {
      return DartCoreTransport._(await AgentIsolate.spawn(options));
    } on Object catch (error) {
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
    final effectiveSessionId =
        (launch.resume != null && launch.resume!.isNotEmpty)
        ? launch.resume!
        : newUuid();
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
      resume: launch.resume,
      sessionId: launch.resume == null ? effectiveSessionId : null,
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
  void write(Map<String, Object?> message) => _agent.write(message);

  @override
  void close() => _agent.close();

  @override
  Future<void> get exited => _agent.exited;
}
