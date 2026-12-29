import 'codex/codex_service.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_runtime.dart';
import 'upstream.dart';

Future<List<RemoteModel>> listUpstreamModels(
  ModelProvider provider,
  String? key,
) async => throw const UpstreamException('Not available on the web.');

Future<Map<String, String>> providerLaunchEnvironment(
  ModelProvider provider,
  String model,
) async => throw const UpstreamException('Not available on the web.');

Future<List<GeneratedImage>> generateImages(
  ModelProvider provider,
  ProviderModel model,
  ImageRequest request, {
  String? session,
  void Function(ProviderAccount account)? onAccount,
}) async => throw const UpstreamException('Not available on the web.');

Future<void> stopModelProxy() async {}

Future<({String baseUrl, String token})?> issuePluginModelProxyToken(
  String pluginId, {
  required String pluginLabel,
  required Set<String> allowedProviders,
}) async => null;

void updatePluginModelProxyProviders(
  String pluginId,
  Set<String> allowedProviders,
) {}

void revokePluginModelProxyToken(String pluginId) {}

final CodexService codexService = CodexUnavailable();
