import 'plugin_manifest.dart';
import 'plugin_runtime_assets.dart';

PluginRuntimeAssets createPluginRuntimeAssets({
  String? kernelsDir,
  String? hostDirOverride,
}) => const _StubPluginRuntimeAssets();

class _StubPluginRuntimeAssets implements PluginRuntimeAssets {
  const _StubPluginRuntimeAssets();

  @override
  Future<KernelHostRuntimePaths?> ensureExtracted() async => null;

  @override
  Future<List<CatalogEntry>> loadCatalog() async => const [];

  @override
  Future<String?> ensureCatalogIcons() async => null;

  @override
  Future<void> extractBundledPlugin(String id, String destDir) =>
      Future.error(UnsupportedError('Plugins are only available on desktop.'));
}
