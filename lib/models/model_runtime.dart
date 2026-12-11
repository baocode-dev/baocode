// What the providers need of the machine: asking an upstream for its
// models, the local proxy, and the environment a session on a provider
// starts with. None of it on the web.

import 'package:bao_plugin_host/bao_plugin_host.dart';

import 'codex/codex_service.dart';
import 'image_api.dart';
import 'launch_environment.dart';
import 'model_provider.dart';
import 'model_runtime_stub.dart'
    if (dart.library.io) 'model_runtime_io.dart'
    as platform;
import 'upstream.dart';

export 'launch_environment.dart' show ProxyEndpoint;

/// [provider]'s models, as it lists them (`GET /v1/models`), asked with
/// [key]. Throws [UpstreamException].
Future<List<RemoteModel>> listUpstreamModels(
  ModelProvider provider,
  String? key,
) => platform.listUpstreamModels(provider, key);

/// The environment (Claude Code's `--settings` `env`) for a session on
/// [provider] that asks for [model] ([requestedModel]): the proxy started
/// for it, if it needs one, and its key read.
Future<Map<String, String>> providerLaunchEnvironment(
  ModelProvider provider,
  String model,
) => platform.providerLaunchEnvironment(provider, model);

/// [request]'s pictures, made by [model] (an image model) of [provider]:
/// the bytes of each (fetched where it answered with a link). Throws
/// [UpstreamException].
Future<List<GeneratedImage>> generateImages(
  ModelProvider provider,
  ProviderModel model,
  ImageRequest request, {
  String? session,
}) => platform.generateImages(provider, model, request, session: session);

/// The ChatGPT (Codex) providers' accounts: signing in, their quota.
CodexService get codexService => platform.codexService;

/// Installs or clears the active [ModelPluginBridge] on the local [ModelProxy]
/// and [ModelProviders]. Passing `null` restores zero-plugin direct mode with
/// zero overhead.
void setModelPluginBridge(ModelPluginBridge? bridge) =>
    platform.setModelPluginBridge(bridge);

/// The currently installed [ModelPluginBridge], or `null` when none is active.
ModelPluginBridge? get modelPluginBridge => platform.modelPluginBridge;

/// Lazily starts the local `127.0.0.1` [ModelProxy] and returns its
/// `(baseUrl, token)` endpoint (as [ProxyEndpoint]), or `null` on platforms
/// without a local proxy.
///
/// When [providerId] is omitted, targets the first enabled connected proxyable
/// provider (or `'_'`, allowing provider-qualified `@<providerId>/<model>` refs
/// to route through the proxy).
Future<ProxyEndpoint?> modelProxyEndpoint([String? providerId]) =>
    platform.modelProxyEndpoint(providerId);

/// Opens [authorizeUrl] in the system browser and listens on loopback for one
/// OAuth callback. Matches [LoopbackAuthHandler] in `bao_plugin_host` so it
/// can be passed directly to `PluginHostServices(openLoopback: ...)`.
Future<LoopbackAuthResult> openPluginLoopbackAuth({
  required String pluginId,
  required Uri authorizeUrl,
  String? callbackPath,
  int? port,
  Duration? timeout,
}) => platform.openPluginLoopbackAuth(
  pluginId: pluginId,
  authorizeUrl: authorizeUrl,
  callbackPath: callbackPath,
  port: port,
  timeout: timeout,
);

/// Stops the local proxy, as the app quits.
Future<void> stopModelProxy() => platform.stopModelProxy();

class UpstreamException implements Exception {
  const UpstreamException(this.message);

  final String message;

  @override
  String toString() => message;
}
