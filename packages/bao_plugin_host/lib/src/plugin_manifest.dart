import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Raised when a `plugin.json` manifest is malformed or violates path safety.
class PluginManifestException implements Exception {
  const PluginManifestException(this.message, {this.manifestPath});

  final String message;
  final String? manifestPath;

  @override
  String toString() => manifestPath == null
      ? 'PluginManifestException: $message'
      : 'PluginManifestException($manifestPath): $message';
}

/// Static declaration of extension points a plugin contributes in `plugin.json`.
class PluginContributes {
  const PluginContributes({
    this.modelProviders = const [],
    this.modelInterceptors = const [],
    this.kernels = const [],
    this.raw = const {},
  });

  final List<String> modelProviders;
  final List<String> modelInterceptors;
  final List<String> kernels;
  final Map<String, Object?> raw;

  bool get isEmpty =>
      modelProviders.isEmpty && modelInterceptors.isEmpty && kernels.isEmpty;

  factory PluginContributes.fromJson(Object? json) {
    if (json is! Map) return const PluginContributes();
    final raw = <String, Object?>{
      for (final entry in json.entries) '${entry.key}': entry.value,
    };

    List<String> readStrings(Object? value) {
      if (value is! List) return const [];
      return [
        for (final item in value)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    }

    final models = raw['models'];
    final providers = <String>[
      ...readStrings(raw['modelProviders']),
      if (models is Map) ...readStrings(models['providers']),
    ];
    final interceptors = <String>[
      ...readStrings(raw['modelInterceptors']),
      if (models is Map) ...readStrings(models['interceptors']),
    ];
    final kernels = readStrings(raw['kernels']);

    return PluginContributes(
      modelProviders: List.unmodifiable(providers),
      modelInterceptors: List.unmodifiable(interceptors),
      kernels: List.unmodifiable(kernels),
      raw: Map.unmodifiable(raw),
    );
  }

  Map<String, Object?> toJson() => {
    if (modelProviders.isNotEmpty || modelInterceptors.isNotEmpty)
      'models': {
        if (modelProviders.isNotEmpty) 'providers': modelProviders,
        if (modelInterceptors.isNotEmpty) 'interceptors': modelInterceptors,
      },
    if (kernels.isNotEmpty) 'kernels': kernels,
  };
}

/// Parsed metadata from `<dir>/<id>/plugin.json`.
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.main,
    required this.rootDir,
    this.description,
    this.icon,
    this.contributes = const PluginContributes(),
    this.configSchema = const {},
    this.defaultConfig = const {},
  });

  final String id;
  final String name;
  final String version;
  final String main;
  final String rootDir;
  final String? description;
  final String? icon;
  final PluginContributes contributes;
  final Map<String, Object?> configSchema;
  final Map<String, Object?> defaultConfig;

  /// Normalized absolute path to the plugin entry module inside [rootDir].
  String get entryPath => p.normalize(p.join(rootDir, main));

  /// Path to the `plugin.json` file.
  String get manifestPath => p.join(rootDir, 'plugin.json');

  static final _idPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$');

  factory PluginManifest.fromJson(
    Map<String, Object?> json, {
    required String rootDir,
    String? manifestPath,
  }) {
    String requireNonEmpty(String field) {
      final value = json[field];
      if (value is! String || value.trim().isEmpty) {
        throw PluginManifestException(
          'Missing or empty required field "$field".',
          manifestPath: manifestPath,
        );
      }
      return value.trim();
    }

    final id = requireNonEmpty('id');
    if (!_idPattern.hasMatch(id)) {
      throw PluginManifestException(
        'Invalid plugin id "$id". Expected alphanumeric/._- identifier.',
        manifestPath: manifestPath,
      );
    }

    final name = requireNonEmpty('name');
    final version = requireNonEmpty('version');
    final main = requireNonEmpty('main');

    final normalizedRoot = p.normalize(p.absolute(rootDir));
    if (p.isAbsolute(main)) {
      throw PluginManifestException(
        'Field "main" must be a relative path inside the plugin directory: "$main".',
        manifestPath: manifestPath,
      );
    }
    final resolvedEntry = p.normalize(p.join(normalizedRoot, main));
    if (!p.isWithin(normalizedRoot, resolvedEntry)) {
      throw PluginManifestException(
        'Field "main" escapes plugin directory: "$main".',
        manifestPath: manifestPath,
      );
    }

    final schemaRaw = json['configSchema'] ?? json['configuration'];
    final configSchema = schemaRaw is Map
        ? Map<String, Object?>.unmodifiable({
            for (final entry in schemaRaw.entries) '${entry.key}': entry.value,
          })
        : const <String, Object?>{};

    final defaults = <String, Object?>{};
    // Extract schema property defaults first, then overlay explicit defaultConfig.
    final properties = configSchema['properties'];
    if (properties is Map) {
      for (final entry in properties.entries) {
        final prop = entry.value;
        if (prop is Map && prop.containsKey('default')) {
          defaults['${entry.key}'] = prop['default'];
        }
      }
    }
    final explicitDefaults = json['defaultConfig'];
    if (explicitDefaults is Map) {
      for (final entry in explicitDefaults.entries) {
        defaults['${entry.key}'] = entry.value;
      }
    }

    return PluginManifest(
      id: id,
      name: name,
      version: version,
      main: main,
      rootDir: normalizedRoot,
      description: json['description'] is String
          ? (json['description'] as String).trim()
          : null,
      icon: json['icon'] is String ? (json['icon'] as String).trim() : null,
      contributes: PluginContributes.fromJson(json['contributes']),
      configSchema: configSchema,
      defaultConfig: Map.unmodifiable(defaults),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'main': main,
    if (description != null) 'description': description,
    if (icon != null) 'icon': icon,
    if (!contributes.isEmpty) 'contributes': contributes.toJson(),
    if (configSchema.isNotEmpty) 'configSchema': configSchema,
    if (defaultConfig.isNotEmpty) 'defaultConfig': defaultConfig,
  };
}

/// Controls where plugins are scanned from, which ones are enabled/disabled,
/// and per-plugin configuration overrides.
class PluginDiscoveryConfig {
  const PluginDiscoveryConfig({
    this.searchDirs = const [],
    this.enabledIds,
    this.disabledIds = const {},
    this.pluginConfigs = const {},
  });

  /// Ordered directories containing `<id>/plugin.json` subdirectories.
  /// When the same plugin `id` appears in multiple directories, later
  /// directories take precedence (e.g. project plugins override user plugins).
  final List<String> searchDirs;

  /// Optional explicit allowlist. When non-null, ONLY plugins whose id is in
  /// [enabledIds] (and not in [disabledIds]) are enabled. When null, every
  /// discovered plugin not in [disabledIds] is enabled.
  final Set<String>? enabledIds;

  /// Plugins explicitly disabled (always takes precedence over [enabledIds]).
  final Set<String> disabledIds;

  /// Per-plugin configuration overrides keyed by plugin id.
  final Map<String, Map<String, Object?>> pluginConfigs;

  /// Whether [pluginId] is enabled under this configuration.
  bool isEnabled(String pluginId) {
    if (disabledIds.contains(pluginId)) return false;
    final allow = enabledIds;
    if (allow != null && !allow.contains(pluginId)) return false;
    return true;
  }

  /// Resolves the effective config for [manifest] by merging
  /// `manifest.defaultConfig` with user overrides from [pluginConfigs].
  Map<String, Object?> configFor(PluginManifest manifest) {
    final override = pluginConfigs[manifest.id];
    if (override == null || override.isEmpty) {
      return Map.unmodifiable(manifest.defaultConfig);
    }
    return Map.unmodifiable(_mergeMaps(manifest.defaultConfig, override));
  }

  static Map<String, Object?> _mergeMaps(
    Map<String, Object?> base,
    Map<String, Object?> override,
  ) {
    final merged = <String, Object?>{...base};
    for (final entry in override.entries) {
      final existing = merged[entry.key];
      final incoming = entry.value;
      if (existing is Map<String, Object?> &&
          incoming is Map<String, Object?>) {
        merged[entry.key] = _mergeMaps(existing, incoming);
      } else {
        merged[entry.key] = incoming;
      }
    }
    return merged;
  }
}

/// A plugin discovered on disk together with its resolved enabled state and
/// merged configuration.
class DiscoveredPlugin {
  const DiscoveredPlugin({
    required this.manifest,
    required this.enabled,
    required this.config,
    this.sourceDir,
  });

  final PluginManifest manifest;
  final bool enabled;
  final Map<String, Object?> config;

  /// Normalized search directory from [PluginDiscoveryConfig.searchDirs] that
  /// supplied this plugin (when multiple directories contain the same id, the
  /// highest-priority later directory wins).
  final String? sourceDir;

  String get id => manifest.id;
}

/// Scans configured plugin roots for `<dir>/<id>/plugin.json` manifests.
class PluginScanner {
  const PluginScanner._();

  /// Scans all [PluginDiscoveryConfig.searchDirs] and returns discovered
  /// plugins sorted by [PluginManifest.id].
  ///
  /// Malformed manifests or missing entry files are reported via [onError] and
  /// skipped rather than aborting discovery.
  static Future<List<DiscoveredPlugin>> scan(
    PluginDiscoveryConfig config, {
    void Function(String path, Object error)? onError,
  }) async {
    final byId = <String, DiscoveredPlugin>{};

    for (final rawDir in config.searchDirs) {
      final trimmed = rawDir.trim();
      if (trimmed.isEmpty) continue;
      final dir = Directory(trimmed);
      if (!dir.existsSync()) continue;

      List<FileSystemEntity> children;
      try {
        children = await dir.list(followLinks: true).toList();
      } on Object catch (error) {
        onError?.call(dir.path, error);
        continue;
      }

      children.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in children) {
        if (entity is! Directory) continue;
        final manifestFile = File(p.join(entity.path, 'plugin.json'));
        if (!manifestFile.existsSync()) continue;

        try {
          final rawText = await manifestFile.readAsString();
          final decoded = jsonDecode(rawText);
          if (decoded is! Map) {
            throw PluginManifestException(
              'Manifest root must be a JSON object.',
              manifestPath: manifestFile.path,
            );
          }
          final map = <String, Object?>{
            for (final entry in decoded.entries) '${entry.key}': entry.value,
          };
          final manifest = PluginManifest.fromJson(
            map,
            rootDir: entity.path,
            manifestPath: manifestFile.path,
          );
          if (!File(manifest.entryPath).existsSync()) {
            throw PluginManifestException(
              'Entry file "${manifest.main}" does not exist at ${manifest.entryPath}.',
              manifestPath: manifestFile.path,
            );
          }
          byId[manifest.id] = DiscoveredPlugin(
            manifest: manifest,
            enabled: config.isEnabled(manifest.id),
            config: config.configFor(manifest),
            sourceDir: p.normalize(p.absolute(dir.path)),
          );
        } on Object catch (error) {
          onError?.call(manifestFile.path, error);
        }
      }
    }

    final result = byId.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    return List.unmodifiable(result);
  }
}
