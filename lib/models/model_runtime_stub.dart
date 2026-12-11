import 'package:bao_plugin_host/bao_plugin_host.dart';

import 'codex/codex_service.dart';
import 'image_api.dart';
import 'model_provider.dart';
import 'model_providers.dart';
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
}) async => throw const UpstreamException('Not available on the web.');

ModelPluginBridge? get modelPluginBridge => null;

void setModelPluginBridge(ModelPluginBridge? bridge) {
  ModelProviders.setDefaultPluginBridge(bridge);
}

Future<ProxyEndpoint?> modelProxyEndpoint([String? providerId]) async => null;

Future<LoopbackAuthResult> openPluginLoopbackAuth({
  required String pluginId,
  required Uri authorizeUrl,
  String? callbackPath,
  int? port,
  Duration? timeout,
}) async => throw const PluginHostException(
  code: 'UNSUPPORTED',
  message: 'Loopback auth is not available on the web.',
);

Future<void> stopModelProxy() async {}

final CodexService codexService = CodexUnavailable();
