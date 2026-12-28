import 'dart:async';

import 'package:bao_remote/client.dart';

import '../tool_plugins/tool_plugins.dart';
import '../tool_plugins/tool_spec.dart';

/// An opted-in command proxy already available on the host's login PATH.
/// Never upload desktop executables or put desktop paths in a remote shell.
class RemoteCommandProxy {
  RemoteCommandProxy._(this.client, this.spec);

  final RemoteClient client;
  final ToolSpec spec;

  static Future<RemoteCommandProxy?> find(
    RemoteClient client,
    String agent,
  ) async {
    for (final spec in ToolPlugins.remoteTools.values.toList()) {
      if (agent != 'claude-code' && !spec.agents.containsKey(agent)) continue;
      final proxy = RemoteCommandProxy._(client, spec);
      final version = await proxy._run(const ['--version']);
      if (version == null ||
          version.code != 0 ||
          !version.text.startsWith('${spec.binary} ')) {
        continue;
      }
      final check = await proxy._run(
        agent == 'claude-code'
            ? const ['hook', 'claude', '--help']
            : const ['rewrite', '--help'],
      );
      if (check?.code == 0 && ToolPlugins.remoteTools[spec.binary] == spec) {
        return proxy;
      }
    }
    return null;
  }

  Future<({int code, String text})?> _run(
    List<String> args, {
    String? cwd,
    Future<void>? cancel,
  }) async {
    final stop = Completer<void>();
    try {
      final result = await client
          .run(
            spec.binary,
            args,
            cwd: cwd,
            cancel: cancel == null
                ? stop.future
                : Future.any([cancel, stop.future]),
          )
          .timeout(const Duration(seconds: 3));
      return (code: result.exitCode, text: result.stdout.trimRight());
    } on TimeoutException {
      stop.complete();
    } on Exception {
      // A missing or incompatible executable must not break the session.
    }
    return null;
  }

  /// Called after the host has authorized the original command. Only a
  /// literal prefix may be added. Never execute stdout as shell code.
  Future<String> rewrite(
    String command,
    String cwd,
    Future<void> cancel,
  ) async {
    final binary = spec.binary;
    if (command.startsWith('$binary ') || command.contains('\x00')) {
      return command;
    }
    final result = await _run(
      ['rewrite', '--', command],
      cwd: cwd,
      cancel: cancel,
    );
    if (result == null) return command;
    if (result.code == 2 && result.text.isNotEmpty) {
      throw StateError(result.text);
    }
    if ((result.code == 0 || result.code == 3) &&
        result.text == '$binary $command') {
      return '$binary $command';
    }
    return command;
  }
}
