import 'plugin_locales_stub.dart'
    if (dart.library.io) 'plugin_locales_io.dart'
    as platform;

/// Maximum size in bytes accepted for a single `locales/<lang>.json` file.
const maxPluginLocaleFileBytes = 256 * 1024;

/// Allowed filename pattern for plugin locale bundles under `locales/`.
final pluginLocaleFileNamePattern = RegExp(r'^[A-Za-z0-9_-]+\.json$');

/// Loads `locales/<lang>.json` string tables from [packageDir] when present,
/// skipping symlinks, oversized files, and invalid filenames or JSON.
///
/// Keys in the returned map are normalized BCP-47 tags (lowercase, `_` → `-`).
Map<String, Map<String, String>> loadPluginLocales(String packageDir) =>
    platform.loadPluginLocales(packageDir);
