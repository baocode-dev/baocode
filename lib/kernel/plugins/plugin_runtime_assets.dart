import 'plugin_manifest.dart';
import 'plugin_runtime_assets_stub.dart'
    if (dart.library.io) 'plugin_runtime_assets_io.dart'
    as platform;

/// Paths to the extracted Bun host runtime files on disk.
class KernelHostRuntimePaths {
  const KernelHostRuntimePaths({
    required this.directory,
    required this.version,
    required this.runnerPath,
    required this.sdkPath,
    required this.acpPath,
    this.catalogPath,
    this.bundledArchivePath,
  });

  final String directory;
  final String version;
  final String runnerPath;
  final String sdkPath;
  final String acpPath;
  final String? catalogPath;
  final String? bundledArchivePath;
}

/// Manages extracting `assets/kernel_host/` into `<kernelsDir>/.runtime/<hash>/`
/// and honoring `BAOCODE_KERNEL_HOST_DIR` for local development.
abstract interface class PluginRuntimeAssets {
  static const envOverrideKey = 'BAOCODE_KERNEL_HOST_DIR';
  static const assetPrefix = 'assets/kernel_host';

  /// Ensures `runner`, `sdk`, `acp`, and auxiliary assets are materialized on
  /// disk, returning null if no runtime assets are available.
  Future<KernelHostRuntimePaths?> ensureExtracted();

  /// Loads `catalog.json` entries (empty list if unavailable or unreadable).
  Future<List<CatalogEntry>> loadCatalog();

  /// Extracts bundled plugin icon files (`<id>/icon.{svg,png,webp,jpg,jpeg}`)
  /// into a cached directory named `<id>.<ext>` for rendering uninstalled
  /// catalog entries. Returns the directory path, or null when unavailable.
  Future<String?> ensureCatalogIcons();

  /// Extracts bundled plugin [id] from `bundled.tar.gz` (or the dev override
  /// directory) into [destDir].
  Future<void> extractBundledPlugin(String id, String destDir);
}

PluginRuntimeAssets createPluginRuntimeAssets({
  String? kernelsDir,
  String? hostDirOverride,
}) => platform.createPluginRuntimeAssets(
  kernelsDir: kernelsDir,
  hostDirOverride: hostDirOverride,
);
