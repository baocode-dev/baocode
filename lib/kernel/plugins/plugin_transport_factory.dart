import '../claude_code/claude_code_transport.dart';
import 'plugin_transport_factory_stub.dart'
    if (dart.library.io) 'plugin_transport_factory_io.dart'
    as platform;

/// Starts a session on the enabled local plugin named by
/// [ClaudeLaunch.pluginId], spoken to over Claude Code's stream-json protocol.
Future<ClaudeCodeTransport> startPlugin(ClaudeLaunch launch) =>
    platform.startPlugin(launch);

/// Starts a session on the enabled plugin [pluginId] (locally when
/// [remoteHost] is null, or on [remoteHost] via `KernelPluginManager.remoteBridge`),
/// spoken to over Claude Code's stream-json protocol.
Future<ClaudeCodeTransport> startPluginTransport(
  String pluginId,
  ClaudeLaunch launch, {
  String? remoteHost,
}) => platform.startPluginTransport(pluginId, launch, remoteHost: remoteHost);
