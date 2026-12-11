// Official BaoCode Plugin Catalog: static JSON index model & loader supporting
// both runtime plugins (`plugin.json` + TypeScript entry) and skill plugins
// (`SKILL.md`). When no `plugins.registryUrl` is configured yet (while the
// official public repository is being established), performs zero network I/O
// and surfaces the bundled official plugins cleanly.

import 'plugin_catalog_stub.dart'
    if (dart.library.io) 'plugin_catalog_io.dart'
    as platform;
import 'plugin_models.dart';

/// Entry kind in BaoCode's unified official plugin repository.
enum CatalogPluginKind {
  /// Bun runtime plugin (`plugin.json` + TypeScript module: kernel, model
  /// provider, or model interceptor).
  runtime,

  /// Prompt / workflow skill plugin (`SKILL.md` folder).
  skill,
}

/// Primary capability badge shown for an official catalog entry.
enum CatalogCapability { kernel, model, interceptor, skill }

/// One entry in the official BaoCode plugin repository index (`registry.json`).
class OfficialCatalogEntry {
  const OfficialCatalogEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.kind,
    required this.capability,
    this.description = '',
    this.icon,
    this.builtin = false,
    this.files = const [],
    this.basePath,
    this.markdownPath,
  });

  final String id;
  final String name;
  final String version;
  final CatalogPluginKind kind;
  final CatalogCapability capability;
  final String description;
  final String? icon;

  /// True when shipped directly inside the BaoCode application bundle.
  final bool builtin;

  /// Relative file list for a `runtime` plugin entry (`["plugin.json", "index.ts", ...]`),
  /// resolved against [basePath] or the registry root.
  final List<String> files;

  /// Relative directory or URL prefix inside the registry repository.
  final String? basePath;

  /// Relative path or URL to `SKILL.md` for a `skill` entry.
  final String? markdownPath;

  /// Synthesizes an official catalog entry from a bundled [ManagedPlugin].
  factory OfficialCatalogEntry.fromManaged(ManagedPlugin plugin) {
    final capability = plugin.kernels.isNotEmpty
        ? CatalogCapability.kernel
        : plugin.modelProviders.isNotEmpty
        ? CatalogCapability.model
        : plugin.modelInterceptors.isNotEmpty
        ? CatalogCapability.interceptor
        : CatalogCapability.kernel;
    return OfficialCatalogEntry(
      id: plugin.id,
      name: plugin.name,
      version: plugin.version,
      kind: CatalogPluginKind.runtime,
      capability: capability,
      description: plugin.description ?? '',
      icon: plugin.icon,
      builtin: plugin.origin != PluginOrigin.installed,
    );
  }

  static OfficialCatalogEntry? tryParse(Map<String, Object?> json) {
    final id = (json['id'] as String?)?.trim();
    final name = (json['name'] as String?)?.trim();
    if (id == null || id.isEmpty || name == null || name.isEmpty) return null;
    final version = (json['version'] as String?)?.trim() ?? '0.1.0';
    final kindRaw = (json['kind'] as String?)?.trim().toLowerCase();
    final kind = kindRaw == 'skill'
        ? CatalogPluginKind.skill
        : CatalogPluginKind.runtime;
    final catRaw = (json['category'] as String?)?.trim().toLowerCase();
    final capability = switch (catRaw) {
      'model' || 'provider' => CatalogCapability.model,
      'interceptor' => CatalogCapability.interceptor,
      'skill' => CatalogCapability.skill,
      _ =>
        kind == CatalogPluginKind.skill
            ? CatalogCapability.skill
            : CatalogCapability.kernel,
    };
    final files = switch (json['files']) {
      final List<Object?> raw => [
        for (final item in raw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ],
      _ => const <String>[],
    };
    return OfficialCatalogEntry(
      id: id,
      name: name,
      version: version,
      kind: kind,
      capability: capability,
      description: (json['description'] as String?)?.trim() ?? '',
      icon: (json['icon'] as String?)?.trim(),
      files: files,
      basePath: (json['path'] as String?)?.trim(),
      markdownPath:
          (json['markdownUrl'] as String?)?.trim() ??
          (json['markdownPath'] as String?)?.trim(),
    );
  }
}

/// Result of inspecting a local folder selected for unified plugin installation.
enum LocalFolderInstallKind { runtimePlugin, skillPlugin, invalid }

/// Inspects [folderPath] and determines whether it is a runtime plugin
/// (`plugin.json`) or a skill plugin (`SKILL.md`).
Future<LocalFolderInstallKind> classifyLocalPluginFolder(String folderPath) =>
    platform.classifyLocalPluginFolder(folderPath);

/// Fetches and parses an official `registry.json` from [registrySource]
/// (an `https://` / `http://` URL or a local file / directory path).
Future<List<OfficialCatalogEntry>> fetchOfficialCatalog(
  String registrySource,
) => platform.fetchOfficialCatalog(registrySource);

/// Downloads and installs a remote/local [entry] from [registrySource].
/// For runtime plugins, stages files and calls [controller.installFromDirectory].
/// For skill plugins, returns the fetched `SKILL.md` content for the caller to
/// write via `CustomizationStore`.
Future<String?> installCatalogEntry({
  required String registrySource,
  required OfficialCatalogEntry entry,
  required PluginController controller,
}) => platform.installCatalogEntry(
  registrySource: registrySource,
  entry: entry,
  controller: controller,
);
