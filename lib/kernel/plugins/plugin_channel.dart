import 'dart:async';

import '../claude_code/claude_code_transport.dart';
import 'plugin_status.dart';

/// Bidirectional line-oriented transport channel for a plugin runner process
/// (local child process over stdio, or remote `baocode-server` stream over
/// SSH/WSL).
abstract interface class PluginTransportChannel {
  Stream<String> get stdoutLines;
  Stream<String> get stderrLines;
  void writeLine(String line);
  Future<int> get exitCode;
  Future<void> close();
}

/// Parameters supplied to a [PluginChannelFactory] when opening a channel.
class PluginChannelRequest {
  const PluginChannelRequest({
    required this.pluginId,
    required this.pluginDir,
    required this.entryPath,
    this.hostInfo,
  });

  final String pluginId;
  final String pluginDir;
  final String entryPath;
  final PluginHostInfo? hostInfo;
}

/// Opens a [PluginTransportChannel] for a plugin runner process.
typedef PluginChannelFactory = Future<PluginTransportChannel> Function(
  PluginChannelRequest request,
);

/// Result returned by `host/downloadAsset`.
typedef PluginDownloadAssetResult = ({String path, int? size});

/// Result returned by `host/forwardLoopback`.
typedef PluginLoopbackForward = ({int localPort, String id});

/// Request passed to `KernelPluginManager.modelProxyConsentHandler` when a
/// plugin declaring `usesAppModels` asks for access to BaoCode's model proxy.
class PluginModelProxyConsentRequest {
  const PluginModelProxyConsentRequest({
    required this.pluginId,
    required this.pluginLabel,
    required this.providers,
  });

  final String pluginId;
  final String pluginLabel;
  final List<
    ({String id, String name, String protocol, int count, bool isPool})
  >
  providers;
}

/// Snapshot returned by `host/readStoreChain`.
typedef PluginStoreChainSnapshot = ({
  List<Map<String, Object?>> chain,
  List<Map<String, Object?>>? extras,
  String? file,
  String? sessionId,
  String? leaf,
});

/// Opened remote plugin runner channel together with the remote machine paths
/// and metadata passed into the JSON-RPC `initialize` request.
class RemotePluginLaunch {
  const RemotePluginLaunch({
    required this.channel,
    required this.hostInfo,
    required this.dataDir,
    required this.pluginDataDir,
    required this.pluginDir,
    required this.entryPath,
    this.proxyEnv = const {},
  });

  final PluginTransportChannel channel;
  final PluginHostInfo hostInfo;
  final String dataDir;
  final String pluginDataDir;
  final String pluginDir;
  final String entryPath;
  final Map<String, String> proxyEnv;
}

/// Pluggable bridge implemented by `RemotePluginHost` (`lib/remote/`) and
/// assigned to `KernelPluginManager.remoteBridge` so `lib/kernel/plugins/` can
/// drive plugins on remote SSH/WSL hosts without importing `lib/remote/`.
abstract interface class RemotePluginBridge {
  /// Ensures the plugin runtime, host bundle, and [pluginId] package are synced
  /// to [host], then starts the runner and returns its [RemotePluginLaunch].
  Future<RemotePluginLaunch> openChannel(
    String host,
    String pluginId, {
    void Function(String stage, double? progress)? onProgress,
  });

  /// Downloads [request.url] on the desktop (verifying `allowedPrefixes` and
  /// `sha512`/`sha256`) and uploads it to [request.destPath] on [host].
  Future<PluginDownloadAssetResult> downloadAsset(
    String host,
    PluginDownloadAssetRequest request, {
    void Function(double? progress)? onProgress,
  });

  /// Forwards [remotePort] on [host] to a local loopback port on the desktop.
  Future<PluginLoopbackForward> forwardLoopback(String host, int remotePort);

  /// Closes a previously opened loopback forward [id].
  Future<void> closeLoopback(String id);

  /// Resolves the current proxy environment variables for processes running on
  /// [host] (reverse-forwarding local loopback proxies when needed). Returns
  /// empty when [host] is not connected or no proxy applies.
  Future<Map<String, String>> proxyEnvironment(String host);

  /// Optionally creates a [ClaudeCodeTransport] for [pluginId] running on
  /// [host] (for example backed by the remote host's `SessionStore` and
  /// `ForeignBrief`). Returning `null` falls back to `PluginClaudeTransport`
  /// wired to [openChannel].
  Future<ClaudeCodeTransport?> startTransport(
    String host,
    String pluginId,
    ClaudeLaunch launch,
  );

  /// Releases any cached remote state for [host] (or all hosts when `null`).
  Future<void> dispose([String? host]);
}
