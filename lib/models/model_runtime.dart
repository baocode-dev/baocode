// What the providers need of the machine: asking an upstream for its
// models, the local proxy, and the environment a session on a provider
// starts with. None of it on the web.

import 'antigravity_images.dart';
import 'codex/codex_service.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_runtime_stub.dart'
    if (dart.library.io) 'model_runtime_io.dart'
    as platform;
import 'upstream.dart';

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
  Future<void>? cancel,
  void Function(ProviderAccount account)? onAccount,
}) => identical(provider, AntigravityImages.provider)
    ? AntigravityImages.generate(request, cancel: cancel)
    : platform.generateImages(
        provider,
        model,
        request,
        session: session,
        onAccount: onAccount,
      );

/// The ChatGPT (Codex) providers' accounts: signing in, their quota.
CodexService get codexService => platform.codexService;

/// Stops the local proxy, as the app quits.
Future<void> stopModelProxy() => platform.stopModelProxy();

/// Issues (or updates) an in-memory scoped token for [pluginId] against the
/// app's loopback model proxy. Returns `null` on web or when
/// [allowedProviders] is empty. Never exposes the main proxy token.
Future<({String baseUrl, String token})?> issuePluginModelProxyToken(
  String pluginId, {
  required String pluginLabel,
  required Set<String> allowedProviders,
}) => platform.issuePluginModelProxyToken(
  pluginId,
  pluginLabel: pluginLabel,
  allowedProviders: allowedProviders,
);

/// Updates [pluginId]'s in-memory provider allowlist (empty set revokes).
void updatePluginModelProxyProviders(
  String pluginId,
  Set<String> allowedProviders,
) => platform.updatePluginModelProxyProviders(pluginId, allowedProviders);

/// Immediately revokes [pluginId]'s scoped token and aborts in-flight streams.
void revokePluginModelProxyToken(String pluginId) =>
    platform.revokePluginModelProxyToken(pluginId);

class UpstreamException implements Exception {
  const UpstreamException(this.message);

  final String message;

  @override
  String toString() => message;
}
