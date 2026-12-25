import '../claude_code/claude_code_transport.dart';

/// Web stub: local agent plugins only run on desktop.
Future<ClaudeCodeTransport> startPlugin(ClaudeLaunch launch) => Future.error(
  const ClaudeUnavailable('Plugins are only available on desktop.'),
);

/// Web stub: agent plugins only run on desktop.
Future<ClaudeCodeTransport> startPluginTransport(
  String pluginId,
  ClaudeLaunch launch, {
  String? remoteHost,
}) => Future.error(
  const ClaudeUnavailable('Plugins are only available on desktop.'),
);
