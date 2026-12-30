import 'package:flutter/foundation.dart' show immutable, mapEquals;
import 'package:path/path.dart' as p;

import '../../update/version.dart' show AppVersion;
import '../agent_kernel.dart';
import '../kernel_types.dart';
import 'plugin_locales.dart';
import 'plugin_status.dart' show PluginAccountsManifest, PluginActionSpec;

export 'plugin_status.dart'
    show
        PluginAccountBalanceOption,
        PluginAccountsManifest,
        PluginActionSpec,
        PluginActionStyle;

/// A user-facing string that may carry either a single default string or a map
/// of BCP-47 locale tags to localized strings (with optional `%key%` lookup
/// from a plugin's `locales/<lang>.json` bundles).
@immutable
class LocalizedText {
  const LocalizedText(Map<String, String> values)
    : _values = values,
      _single = null;

  const LocalizedText.plain(String value) : _values = const {}, _single = value;

  static const empty = LocalizedText.plain('');

  final Map<String, String> _values;
  final String? _single;

  /// Normalizes a locale tag to lowercase hyphen-separated form (`zh_CN` →
  /// `zh-cn`).
  static String normalizeLocale(String locale) =>
      locale.trim().toLowerCase().replaceAll('_', '-');

  /// If [raw] is a `%key%` placeholder string, returns `key`; otherwise `null`.
  static String? placeholderKeyOf(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.length <= 2 ||
        !trimmed.startsWith('%') ||
        !trimmed.endsWith('%')) {
      return null;
    }
    final inner = trimmed.substring(1, trimmed.length - 1).trim();
    if (inner.isEmpty || inner.contains('%')) return null;
    return inner;
  }

  /// Parses [raw] as a [LocalizedText], supporting:
  /// - plain `String` (expanding `%key%` across [locales] when present),
  /// - `Map<String, Object?>` (`{"en": "...", "zh": "...", "vi": "..."}`).
  ///
  /// Returns [LocalizedText.empty] when [raw] is null, blank, or unsupported.
  factory LocalizedText.parse(
    Object? raw, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    if (raw == null) return empty;
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return empty;
      final key = placeholderKeyOf(trimmed);
      if (key != null && locales.isNotEmpty) {
        final resolved = <String, String>{};
        for (final MapEntry(key: lang, value: table) in locales.entries) {
          final match = table[key];
          if (match == null) continue;
          final value = match.trim();
          if (value.isEmpty) continue;
          final tag = normalizeLocale(lang);
          if (tag.isNotEmpty) resolved[tag] = value;
        }
        if (resolved.isNotEmpty) {
          return LocalizedText(Map.unmodifiable(resolved));
        }
      }
      return LocalizedText.plain(trimmed);
    }
    if (raw is Map) {
      final resolved = <String, String>{};
      for (final MapEntry(:key, :value) in raw.entries) {
        if (key is! String || value is! String) continue;
        final tag = normalizeLocale(key);
        final text = value.trim();
        if (tag.isNotEmpty && text.isNotEmpty) {
          resolved[tag] = text;
        }
      }
      if (resolved.isEmpty) return empty;
      return LocalizedText(Map.unmodifiable(resolved));
    }
    return empty;
  }

  /// Like [LocalizedText.parse], returning `null` instead of [empty].
  static LocalizedText? parseOptional(
    Object? raw, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    final parsed = LocalizedText.parse(raw, locales: locales);
    return parsed.isEmpty ? null : parsed;
  }

  /// Locale map backing this text (a single plain string is exposed as
  /// `{'en': value}`, or empty when blank).
  Map<String, String> get values {
    final single = _single;
    if (single != null) {
      return single.isEmpty ? const {} : {'en': single};
    }
    return _values;
  }

  bool get isEmpty => _single != null ? _single.isEmpty : _values.isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// Resolves the best-matching translation for [locale]: normalizes `_` → `-`
  /// and lowercase, checks the exact tag and progressively shorter subtag
  /// prefixes (e.g. `zh-hans-cn` → `zh-hans` → `zh`), then `'en'`, then the
  /// first available entry, or `''` if empty.
  String resolve([String locale = 'en']) {
    final single = _single;
    if (single != null) return single;
    if (_values.isEmpty) return '';
    String? lookup(String tag) {
      if (_values[tag] case final exact?) return exact;
      for (final MapEntry(:key, :value) in _values.entries) {
        if (normalizeLocale(key) == tag) return value;
      }
      return null;
    }

    var tag = normalizeLocale(locale);
    while (tag.isNotEmpty) {
      if (lookup(tag) case final hit?) return hit;
      final dash = tag.lastIndexOf('-');
      if (dash <= 0) break;
      tag = tag.substring(0, dash);
    }
    if (lookup('en') case final english?) return english;
    return _values.values.firstOrNull ?? '';
  }

  String get fallback => resolve('en');

  /// Serializes as a plain string when holding a single default (`en`) entry,
  /// otherwise as a locale map.
  Object toJson() {
    final single = _single;
    if (single != null) return single;
    if (_values.isEmpty) return '';
    if (_values.length == 1 && normalizeLocale(_values.keys.first) == 'en') {
      return _values.values.first;
    }
    return Map<String, String>.from(_values);
  }

  Map<String, String> _normalizedEntries() {
    final single = _single;
    if (single != null) {
      return single.isEmpty ? const {} : {'en': single};
    }
    return {
      for (final MapEntry(:key, :value) in _values.entries)
        normalizeLocale(key): value,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is LocalizedText &&
      mapEquals(_normalizedEntries(), other._normalizedEntries());

  @override
  int get hashCode {
    final entries = _normalizedEntries().entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return Object.hashAll([
      for (final entry in entries) Object.hash(entry.key, entry.value),
    ]);
  }

  @override
  String toString() => fallback;
}

/// How a plugin icon is specified in `baocode.icon` or `catalog.json`.
sealed class PluginIconSpec {
  const PluginIconSpec();

  static PluginIconSpec? fromJson(Object? raw) {
    if (raw is! Map) return null;
    if (raw['brand'] case final String brand when brand.trim().isNotEmpty) {
      return BrandPluginIcon(brand.trim());
    }
    if (raw['svg'] case final String svg when svg.trim().isNotEmpty) {
      return FilePluginIcon(
        svg.trim(),
        isSvg: true,
        darkRelativePath: _optionalNonEmpty(raw['svgDark']),
        monochrome: raw['monochrome'] is bool
            ? raw['monochrome'] as bool
            : null,
      );
    }
    if (raw['image'] case final String image when image.trim().isNotEmpty) {
      return FilePluginIcon(
        image.trim(),
        isSvg: false,
        darkRelativePath: _optionalNonEmpty(raw['imageDark']),
        monochrome: raw['monochrome'] is bool
            ? raw['monochrome'] as bool
            : null,
      );
    }
    return null;
  }

  Map<String, Object?> toJson();
}

final class BrandPluginIcon extends PluginIconSpec {
  const BrandPluginIcon(this.brand);

  final String brand;

  @override
  Map<String, Object?> toJson() => {'brand': brand};

  @override
  bool operator ==(Object other) =>
      other is BrandPluginIcon && other.brand == brand;

  @override
  int get hashCode => brand.hashCode;
}

final class FilePluginIcon extends PluginIconSpec {
  const FilePluginIcon(
    this.path, {
    required this.isSvg,
    this.darkRelativePath,
    this.monochrome,
  });

  /// Relative path inside the plugin package directory.
  final String path;
  final bool isSvg;

  /// Optional relative path to the dark-theme icon variant (used when drawn on
  /// dark surfaces where the caller's foreground color is light).
  final String? darkRelativePath;

  /// Optional override controlling whether the icon is tinted with the caller's
  /// foreground color. When null, SVGs using only `currentColor` are tinted and
  /// all other SVGs preserve their original colors.
  final bool? monochrome;

  @override
  Map<String, Object?> toJson() => {
    isSvg ? 'svg' : 'image': path,
    isSvg ? 'svgDark' : 'imageDark': ?darkRelativePath,
    'monochrome': ?monochrome,
  };

  @override
  bool operator ==(Object other) =>
      other is FilePluginIcon &&
      other.path == path &&
      other.isSvg == isSvg &&
      other.darkRelativePath == darkRelativePath &&
      other.monochrome == monochrome;

  @override
  int get hashCode => Object.hash(path, isSvg, darkRelativePath, monochrome);
}

/// CLI metadata declared under `baocode.cli` or `catalog.json`.
class PluginCliSpec {
  const PluginCliSpec({
    required this.binary,
    this.installCommand,
    this.homepage,
    this.loginHint,
    this._localizedLoginHint,
    this.alternates = const [],
  });

  factory PluginCliSpec.fromJson(
    Map<Object?, Object?> json, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    final binary = _optionalNonEmpty(json['binary']);
    if (binary == null) {
      throw const FormatException(
        'baocode.cli.binary must be a non-empty string.',
      );
    }
    final localizedLoginHint = LocalizedText.parseOptional(
      json['loginHint'],
      locales: locales,
    );
    return PluginCliSpec(
      binary: binary,
      installCommand: _optionalNonEmpty(json['installCommand']),
      homepage: _optionalNonEmpty(json['homepage']),
      loginHint: localizedLoginHint?.fallback,
      localizedLoginHint: localizedLoginHint,
      alternates: [
        for (final entry in (json['alternates'] as List?) ?? const [])
          if (entry is String && entry.trim().isNotEmpty) entry.trim(),
      ],
    );
  }

  final String binary;
  final String? installCommand;
  final String? homepage;
  final String? loginHint;
  final LocalizedText? _localizedLoginHint;
  final List<String> alternates;

  LocalizedText? get localizedLoginHint =>
      _localizedLoginHint ??
      (loginHint == null ? null : LocalizedText.plain(loginHint!));

  String? loginHintFor(String locale) => localizedLoginHint?.resolve(locale);

  Map<String, Object?> toJson() => {
    'binary': binary,
    'installCommand': ?installCommand,
    'homepage': ?homepage,
    if (localizedLoginHint case final hint?) 'loginHint': hint.toJson(),
    if (alternates.isNotEmpty) 'alternates': alternates,
  };
}

enum PluginConfigFieldType {
  string('string'),
  boolean('boolean'),
  number('number'),
  enumeration('enum');

  const PluginConfigFieldType(this.jsonName);

  final String jsonName;

  static PluginConfigFieldType? parse(Object? raw) => switch (raw) {
    'string' => PluginConfigFieldType.string,
    'boolean' => PluginConfigFieldType.boolean,
    'number' => PluginConfigFieldType.number,
    'enum' => PluginConfigFieldType.enumeration,
    _ => null,
  };
}

/// One field declared in `baocode.configSchema`.
class PluginConfigField {
  const PluginConfigField({
    required this.key,
    required this.type,
    required this.title,
    this._localizedTitle,
    this.description,
    this._localizedDescription,
    this.defaultValue,
    this.enumValues = const [],
    this.enumLabels = const {},
    this.secret = false,
    this.required = false,
    this.placeholder,
    this._localizedPlaceholder,
    this.group,
    this._localizedGroup,
    this.pathKind,
  });

  factory PluginConfigField.fromJson(
    String key,
    Map<Object?, Object?> json, {
    Map<String, Map<String, String>> locales = const {},
  }) {
    if (key.isEmpty || key.contains('\x00')) {
      throw FormatException('Invalid configSchema key: "$key".');
    }
    final type = PluginConfigFieldType.parse(json['type']);
    if (type == null) {
      throw FormatException(
        'configSchema.$key.type must be string, boolean, number, or enum.',
      );
    }
    final enumValues = [
      for (final value
          in (json['enum'] as List? ?? json['enumValues'] as List?) ?? const [])
        if (value is String) value,
    ];
    if (type == PluginConfigFieldType.enumeration && enumValues.isEmpty) {
      throw FormatException(
        'configSchema.$key with type "enum" must list at least one value.',
      );
    }
    final enumLabels = <String, LocalizedText>{};
    if (json['enumLabels'] case final Map rawLabels) {
      for (final MapEntry(key: rawVal, value: rawLabel) in rawLabels.entries) {
        if (rawVal is! String) continue;
        final parsed = LocalizedText.parseOptional(rawLabel, locales: locales);
        if (parsed != null) enumLabels[rawVal] = parsed;
      }
    }
    final pathKind = switch (_optionalNonEmpty(json['pathKind'])) {
      'file' || 'directory' => _optionalNonEmpty(json['pathKind']),
      null => null,
      final other => throw FormatException(
        'configSchema.$key.pathKind must be "file" or "directory" (got "$other").',
      ),
    };
    final localizedTitle =
        LocalizedText.parseOptional(json['title'], locales: locales) ??
        LocalizedText.plain(key);
    final localizedDescription = LocalizedText.parseOptional(
      json['description'],
      locales: locales,
    );
    final localizedPlaceholder = LocalizedText.parseOptional(
      json['placeholder'],
      locales: locales,
    );
    final localizedGroup = LocalizedText.parseOptional(
      json['group'],
      locales: locales,
    );
    return PluginConfigField(
      key: key,
      type: type,
      title: localizedTitle.fallback,
      localizedTitle: localizedTitle,
      description: localizedDescription?.fallback,
      localizedDescription: localizedDescription,
      defaultValue: json.containsKey('default')
          ? json['default']
          : json['defaultValue'],
      enumValues: enumValues,
      enumLabels: enumLabels.isEmpty ? const {} : Map.unmodifiable(enumLabels),
      secret: json['secret'] == true,
      required: json['required'] == true,
      placeholder: localizedPlaceholder?.fallback,
      localizedPlaceholder: localizedPlaceholder,
      group: localizedGroup?.fallback,
      localizedGroup: localizedGroup,
      pathKind: pathKind,
    );
  }

  final String key;
  final PluginConfigFieldType type;
  final String title;
  final LocalizedText? _localizedTitle;
  final String? description;
  final LocalizedText? _localizedDescription;
  final Object? defaultValue;
  final List<String> enumValues;
  final Map<String, LocalizedText> enumLabels;
  final bool secret;
  final bool required;
  final String? placeholder;
  final LocalizedText? _localizedPlaceholder;
  final String? group;
  final LocalizedText? _localizedGroup;

  /// `'file'` or `'directory'` when a string field accepts a filesystem path.
  final String? pathKind;

  LocalizedText get localizedTitle =>
      _localizedTitle ?? LocalizedText.plain(title);
  LocalizedText? get localizedDescription =>
      _localizedDescription ??
      (description == null ? null : LocalizedText.plain(description!));
  LocalizedText? get localizedPlaceholder =>
      _localizedPlaceholder ??
      (placeholder == null ? null : LocalizedText.plain(placeholder!));
  LocalizedText? get localizedGroup =>
      _localizedGroup ?? (group == null ? null : LocalizedText.plain(group!));

  String titleFor(String locale) => localizedTitle.resolve(locale);
  String? descriptionFor(String locale) =>
      localizedDescription?.resolve(locale);
  String? placeholderFor(String locale) =>
      localizedPlaceholder?.resolve(locale);
  String? groupFor(String locale) => localizedGroup?.resolve(locale);

  String enumLabelFor(String value, String locale) =>
      enumLabels[value]?.resolve(locale) ?? value;

  Map<String, Object?> toJson() => {
    'type': type.jsonName,
    'title': localizedTitle.toJson(),
    if (localizedDescription case final d?) 'description': d.toJson(),
    if (defaultValue != null) 'default': defaultValue,
    if (enumValues.isNotEmpty) 'enum': enumValues,
    if (enumLabels.isNotEmpty)
      'enumLabels': {
        for (final MapEntry(:key, :value) in enumLabels.entries)
          key: value.toJson(),
      },
    if (secret) 'secret': true,
    if (required) 'required': true,
    if (localizedPlaceholder case final ph?) 'placeholder': ph.toJson(),
    if (localizedGroup case final g?) 'group': g.toJson(),
    'pathKind': ?pathKind,
  };
}

/// Parsed and validated `package.json` `baocode` manifest for a kernel plugin.
class KernelPluginManifest {
  const KernelPluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.label,
    required this.description,
    required this.entry,
    this.apiVersion = 1,
    this.minAppVersion,
    this._localizedLabel,
    this._localizedDescription,
    this.icon,
    this.capabilities = const {},
    this.platforms = const [],
    this.cli,
    this.configSchema = const [],
    this.hasRuntimeDependencies = false,
    this.homepage,
    this.protocolMode = defaultProtocolMode,
    this.supportsRemote = false,
    this.usesAppModels = false,
    this.legacyKernelIds = const [],
    this.skillsDir,
    this.mcpServers = const {},
    this.actions = const [],
    this.accounts,
  });

  static const supportedApiVersion = 2;
  static const supportedApiVersions = {1, 2};
  static const defaultProtocolMode = 'events';
  static const claudeStreamProtocolMode = 'claude-stream';
  static const supportedProtocolModes = {
    defaultProtocolMode,
    claudeStreamProtocolMode,
  };
  static const reservedIds = {'claude-code'};
  static const hostProvidedPackages = {
    '@baocode/kernel-sdk',
    '@baocode/kernel-acp',
  };
  static final idPattern = RegExp(r'^[a-z0-9][a-z0-9-]{0,62}$');
  static final legacyIdPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,62}$');
  static final _windowsDrive = RegExp(r'^[A-Za-z]:');

  final int apiVersion;

  /// Optional minimum BaoCode application version declared under
  /// `baocode.minAppVersion` (e.g. `"2.0.15"`).
  final String? minAppVersion;
  final String id;
  final String name;
  final String version;
  final String label;
  final String description;
  final LocalizedText? _localizedLabel;
  final LocalizedText? _localizedDescription;

  /// Normalized POSIX-style relative path to the plugin entry inside its
  /// package directory (e.g. `src/index.ts`).
  final String entry;
  final PluginIconSpec? icon;
  final Set<KernelCapability> capabilities;
  final List<String> platforms;
  final PluginCliSpec? cli;
  final List<PluginConfigField> configSchema;
  final bool hasRuntimeDependencies;
  final String? homepage;

  /// `'events'` (default) or `'claude-stream'`.
  final String protocolMode;
  final bool supportsRemote;

  /// Whether the plugin declares intent to call BaoCode's local model proxy
  /// via `host.modelProxy()` (still requires explicit user consent and a
  /// per-provider allowlist).
  final bool usesAppModels;
  final List<String> legacyKernelIds;

  /// Optional normalized POSIX-style relative path to bundled skills inside the
  /// package directory (e.g. `skills`).
  final String? skillsDir;

  /// Optional declared MCP server configurations keyed by server name.
  final Map<String, Object?> mcpServers;

  /// Static actions declared under `baocode.actions`.
  final List<PluginActionSpec> actions;

  /// Optional declarative multi-account / load-balancing configuration under
  /// `baocode.accounts`.
  final PluginAccountsManifest? accounts;

  LocalizedText get localizedLabel =>
      _localizedLabel ?? LocalizedText.plain(label);

  LocalizedText get localizedDescription =>
      _localizedDescription ?? LocalizedText.plain(description);

  String labelFor(String locale) => localizedLabel.resolve(locale);

  String descriptionFor(String locale) => localizedDescription.resolve(locale);

  /// Keys of configuration fields marked `secret: true`.
  Set<String> get secretKeys => {
    for (final field in configSchema)
      if (field.secret) field.key,
  };

  /// Whether this plugin supports the operating system name (`macos`,
  /// `windows`, `linux`). Empty [platforms] means all platforms.
  bool supportsPlatform(String operatingSystem) =>
      platforms.isEmpty || platforms.contains(operatingSystem);

  /// Whether this plugin's optional `minAppVersion` is satisfied by
  /// [appVersion].
  bool isCompatibleWithApp(AppVersion appVersion) {
    final min = minAppVersion;
    if (min == null) return true;
    final parsed = AppVersion.tryParse(min);
    return parsed != null && appVersion >= parsed;
  }

  /// Parses [packageJson] as a kernel plugin manifest.
  ///
  /// When [packageDir] and [fileExists] are given, fallback entrypoints
  /// (`./index.ts`, `./index.js`) are checked against the filesystem.
  /// Entry and file icon paths are always validated to stay within the package
  /// root (no absolute paths, no `..` escapes).
  static KernelPluginManifest parse(
    Map<Object?, Object?> packageJson, {
    String? packageDir,
    bool Function(String path)? fileExists,
    Map<String, Map<String, String>>? locales,
  }) {
    final name = _optionalNonEmpty(packageJson['name']);
    if (name == null) {
      throw const FormatException(
        'package.json must declare a non-empty "name".',
      );
    }
    final version = _optionalNonEmpty(packageJson['version']) ?? '0.0.0';
    final rawBaocode = packageJson['baocode'];
    if (rawBaocode is! Map) {
      throw const FormatException(
        'package.json must contain a "baocode" object.',
      );
    }
    final baocode = rawBaocode;
    if (baocode['type'] != 'kernel') {
      throw FormatException(
        'baocode.type must be "kernel" (got "${baocode['type']}").',
      );
    }
    final rawApiVersion = baocode['apiVersion'];
    final int apiVersion;
    if (rawApiVersion is int && supportedApiVersions.contains(rawApiVersion)) {
      apiVersion = rawApiVersion;
    } else {
      throw FormatException(
        'Unsupported baocode.apiVersion: $rawApiVersion (expected 1 or 2).',
      );
    }
    final rawMinAppVersion = baocode['minAppVersion'];
    String? minAppVersion;
    if (rawMinAppVersion != null) {
      if (rawMinAppVersion is! String || rawMinAppVersion.trim().isEmpty) {
        throw const FormatException(
          'baocode.minAppVersion must be a non-empty version string.',
        );
      }
      minAppVersion = rawMinAppVersion.trim();
      if (AppVersion.tryParse(minAppVersion) == null) {
        throw FormatException(
          'baocode.minAppVersion must be a valid version (got "$minAppVersion").',
        );
      }
    }
    final id = _optionalNonEmpty(baocode['id']);
    if (id == null || !idPattern.hasMatch(id)) {
      throw FormatException(
        'baocode.id must match ^[a-z0-9][a-z0-9-]{0,62}\$ (got "$id").',
      );
    }
    if (reservedIds.contains(id)) {
      throw FormatException(
        'baocode.id "$id" is reserved for a built-in agent.',
      );
    }

    final resolvedLocales =
        locales ??
        (packageDir != null ? loadPluginLocales(packageDir) : const {});

    final rawLabel = baocode['label'];
    if (rawLabel != null && rawLabel is! String && rawLabel is! Map) {
      throw const FormatException(
        'baocode.label must be a string or localized text map.',
      );
    }
    final localizedLabel = LocalizedText.parse(
      rawLabel,
      locales: resolvedLocales,
    );
    if (localizedLabel.isEmpty) {
      throw const FormatException(
        'baocode.label must be a non-empty string or localized text map.',
      );
    }
    final rawDescription = baocode['description'];
    if (rawDescription != null &&
        rawDescription is! String &&
        rawDescription is! Map) {
      throw const FormatException(
        'baocode.description must be a string or localized text map.',
      );
    }
    final localizedDescription = LocalizedText.parse(
      rawDescription,
      locales: resolvedLocales,
    );

    final rawEntry = _resolveEntry(
      packageJson,
      baocode,
      packageDir: packageDir,
      fileExists: fileExists,
    );
    final entry = normalizeContainedRelativePath(rawEntry, label: 'entry');

    final icon = PluginIconSpec.fromJson(baocode['icon']);
    final validatedIcon = _validateIcon(icon, packageDir: packageDir);

    if (packageDir != null) {
      resolveContainedPath(packageDir, entry, label: 'entry');
    }

    final capabilities = parseCapabilities(baocode['capabilities']);
    final platforms = [
      for (final platform in (baocode['platforms'] as List?) ?? const [])
        if (platform is String && platform.trim().isNotEmpty)
          platform.trim().toLowerCase(),
    ];
    final cli = switch (baocode['cli']) {
      null => null,
      final Map rawCli => PluginCliSpec.fromJson(
        rawCli,
        locales: resolvedLocales,
      ),
      _ => throw const FormatException('baocode.cli must be an object.'),
    };

    final configSchema = <PluginConfigField>[];
    final rawSchema = baocode['configSchema'];
    if (rawSchema != null) {
      if (rawSchema is! Map) {
        throw const FormatException('baocode.configSchema must be an object.');
      }
      for (final MapEntry(:key, :value) in rawSchema.entries) {
        if (key is! String || value is! Map) {
          throw FormatException('baocode.configSchema.$key must be an object.');
        }
        configSchema.add(
          PluginConfigField.fromJson(key, value, locales: resolvedLocales),
        );
      }
    }

    final rawProtocolMode = baocode['protocolMode'];
    final String protocolMode;
    if (rawProtocolMode == null) {
      protocolMode = defaultProtocolMode;
    } else if (rawProtocolMode is String &&
        supportedProtocolModes.contains(rawProtocolMode.trim())) {
      protocolMode = rawProtocolMode.trim();
    } else {
      throw FormatException(
        'baocode.protocolMode must be "events" or "claude-stream" '
        '(got "$rawProtocolMode").',
      );
    }

    final supportsRemote = baocode['supportsRemote'] == true;
    final usesAppModels = baocode['usesAppModels'] == true;
    final legacyKernelIds = _parseLegacyIds(baocode['legacyKernelIds']);

    final rawSkillsDir = baocode.containsKey('skillsDir')
        ? baocode['skillsDir']
        : baocode['skills'];
    String? skillsDir;
    if (rawSkillsDir != null) {
      if (rawSkillsDir is! String || rawSkillsDir.trim().isEmpty) {
        throw const FormatException(
          'baocode.skillsDir must be a non-empty relative path.',
        );
      }
      skillsDir = normalizeContainedRelativePath(
        rawSkillsDir,
        label: 'skillsDir',
      );
      if (packageDir != null) {
        resolveContainedPath(packageDir, skillsDir, label: 'skillsDir');
      }
    }

    final Map<String, Object?> mcpServers;
    final rawMcpServers = baocode['mcpServers'];
    if (rawMcpServers == null) {
      mcpServers = const {};
    } else if (rawMcpServers is Map) {
      mcpServers = Map.unmodifiable({
        for (final MapEntry(:key, :value) in rawMcpServers.entries)
          if (key is String && key.trim().isNotEmpty) key.trim(): value,
      });
    } else {
      throw const FormatException('baocode.mcpServers must be an object.');
    }

    final actions = <PluginActionSpec>[];
    final rawActions = baocode['actions'];
    if (rawActions != null) {
      if (rawActions is! List) {
        throw const FormatException('baocode.actions must be an array.');
      }
      for (final item in rawActions) {
        if (item is! Map) {
          throw const FormatException(
            'Each entry in baocode.actions must be an object.',
          );
        }
        actions.add(PluginActionSpec.fromJson(item, locales: resolvedLocales));
      }
    }

    final rawAccounts = baocode['accounts'];
    if (rawAccounts != null && rawAccounts is! Map) {
      throw const FormatException('baocode.accounts must be an object.');
    }
    final accounts = rawAccounts is Map
        ? PluginAccountsManifest.fromJson(rawAccounts, locales: resolvedLocales)
        : null;

    final hasRuntimeDeps =
        _hasRuntimeDeps(packageJson['dependencies']) ||
        _hasRuntimeDeps(packageJson['optionalDependencies']);

    return KernelPluginManifest(
      apiVersion: apiVersion,
      minAppVersion: minAppVersion,
      id: id,
      name: name,
      version: version,
      label: localizedLabel.fallback,
      localizedLabel: localizedLabel,
      description: localizedDescription.fallback,
      localizedDescription: localizedDescription,
      entry: entry,
      icon: validatedIcon,
      capabilities: capabilities,
      platforms: platforms,
      cli: cli,
      configSchema: configSchema,
      hasRuntimeDependencies: hasRuntimeDeps,
      homepage: _optionalNonEmpty(packageJson['homepage']) ?? cli?.homepage,
      protocolMode: protocolMode,
      supportsRemote: supportsRemote,
      usesAppModels: usesAppModels,
      legacyKernelIds: legacyKernelIds,
      skillsDir: skillsDir,
      mcpServers: mcpServers,
      actions: actions.isEmpty ? const [] : List.unmodifiable(actions),
      accounts: accounts,
    );
  }

  /// Restores a cached manifest previously encoded with [toJson].
  factory KernelPluginManifest.fromJson(Map<Object?, Object?> json) {
    final id = _optionalNonEmpty(json['id']);
    final name = _optionalNonEmpty(json['name']);
    final localizedLabel = LocalizedText.parse(json['label']);
    final entry = _optionalNonEmpty(json['entry']);
    if (id == null ||
        !idPattern.hasMatch(id) ||
        reservedIds.contains(id) ||
        name == null ||
        localizedLabel.isEmpty ||
        entry == null) {
      throw const FormatException('Invalid cached plugin manifest.');
    }
    final normalizedEntry = normalizeContainedRelativePath(
      entry,
      label: 'entry',
    );
    final rawIcon = PluginIconSpec.fromJson(json['icon']);
    final icon = _validateIcon(rawIcon);
    final configSchema = <PluginConfigField>[];
    if (json['configSchema'] case final Map rawSchema) {
      for (final MapEntry(:key, :value) in rawSchema.entries) {
        if (key is String && value is Map) {
          configSchema.add(PluginConfigField.fromJson(key, value));
        }
      }
    }
    final rawSkillsDir = _optionalNonEmpty(json['skillsDir']);
    final skillsDir = rawSkillsDir == null
        ? null
        : normalizeContainedRelativePath(rawSkillsDir, label: 'skillsDir');
    final protocolMode = switch (_optionalNonEmpty(json['protocolMode'])) {
      final mode? when supportedProtocolModes.contains(mode) => mode,
      _ => defaultProtocolMode,
    };
    final mcpServers = switch (json['mcpServers']) {
      final Map raw => Map<String, Object?>.unmodifiable({
        for (final MapEntry(:key, :value) in raw.entries)
          if (key is String) key: value,
      }),
      _ => const <String, Object?>{},
    };
    final actions = [
      for (final item in (json['actions'] as List?) ?? const [])
        ?PluginActionSpec.tryFromJson(item),
    ];
    final localizedDescription = LocalizedText.parse(json['description']);
    final rawApi = json['apiVersion'];
    final apiVersion = rawApi is int && supportedApiVersions.contains(rawApi)
        ? rawApi
        : 1;
    return KernelPluginManifest(
      apiVersion: apiVersion,
      minAppVersion: _optionalNonEmpty(json['minAppVersion']),
      id: id,
      name: name,
      version: _optionalNonEmpty(json['version']) ?? '0.0.0',
      label: localizedLabel.fallback,
      localizedLabel: localizedLabel,
      description: localizedDescription.fallback,
      localizedDescription: localizedDescription,
      entry: normalizedEntry,
      icon: icon,
      capabilities: parseCapabilities(json['capabilities']),
      platforms: [
        for (final item in (json['platforms'] as List?) ?? const [])
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ],
      cli: switch (json['cli']) {
        final Map rawCli => PluginCliSpec.fromJson(rawCli),
        _ => null,
      },
      configSchema: configSchema,
      hasRuntimeDependencies: json['hasRuntimeDependencies'] == true,
      homepage: _optionalNonEmpty(json['homepage']),
      protocolMode: protocolMode,
      supportsRemote: json['supportsRemote'] == true,
      usesAppModels: json['usesAppModels'] == true,
      legacyKernelIds: _parseLegacyIds(json['legacyKernelIds']),
      skillsDir: skillsDir,
      mcpServers: mcpServers,
      actions: actions.isEmpty ? const [] : List.unmodifiable(actions),
      accounts: PluginAccountsManifest.tryFromJson(json['accounts']),
    );
  }

  Map<String, Object?> toJson() => {
    if (apiVersion != 1) 'apiVersion': apiVersion,
    'minAppVersion': ?minAppVersion,
    'id': id,
    'name': name,
    'version': version,
    'label': localizedLabel.toJson(),
    'description': localizedDescription.toJson(),
    'entry': entry,
    if (icon case final icon?) 'icon': icon.toJson(),
    'capabilities': [for (final cap in capabilities) cap.name],
    if (platforms.isNotEmpty) 'platforms': platforms,
    if (cli case final cli?) 'cli': cli.toJson(),
    if (configSchema.isNotEmpty)
      'configSchema': {
        for (final field in configSchema) field.key: field.toJson(),
      },
    if (hasRuntimeDependencies) 'hasRuntimeDependencies': true,
    'homepage': ?homepage,
    if (protocolMode != defaultProtocolMode) 'protocolMode': protocolMode,
    if (supportsRemote) 'supportsRemote': true,
    if (usesAppModels) 'usesAppModels': true,
    if (legacyKernelIds.isNotEmpty) 'legacyKernelIds': legacyKernelIds,
    'skillsDir': ?skillsDir,
    if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
    if (actions.isNotEmpty) 'actions': [for (final a in actions) a.toJson()],
    if (accounts case final acc?) 'accounts': acc.toJson(),
  };

  static List<String> _parseLegacyIds(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final trimmed = item.trim();
      if (trimmed.isEmpty ||
          reservedIds.contains(trimmed) ||
          !legacyIdPattern.hasMatch(trimmed)) {
        continue;
      }
      if (!out.contains(trimmed)) out.add(trimmed);
    }
    return out.isEmpty ? const [] : List.unmodifiable(out);
  }

  /// Parses capability names to [KernelCapability], ignoring unknown values
  /// for forward compatibility.
  static Set<KernelCapability> parseCapabilities(Object? raw) {
    if (raw is! List) return const {};
    final byName = KernelCapability.values.asNameMap();
    return {
      for (final item in raw)
        if (item is String) ?byName[item],
    };
  }

  /// Validates that [relativePath] is a relative path that cannot escape a
  /// package root, and returns its normalized POSIX form (e.g. `src/index.ts`).
  static String normalizeContainedRelativePath(
    String relativePath, {
    String label = 'path',
  }) {
    final trimmed = relativePath.trim();
    if (trimmed.isEmpty) {
      throw FormatException('Plugin $label must not be empty.');
    }
    if (trimmed.contains('\x00')) {
      throw FormatException('Plugin $label contains a null byte.');
    }
    final slash = trimmed.replaceAll('\\', '/');
    if (slash.startsWith('/') ||
        slash.startsWith('~') ||
        _windowsDrive.hasMatch(slash) ||
        p.posix.isAbsolute(slash) ||
        p.windows.isAbsolute(trimmed)) {
      throw FormatException('Plugin $label must be relative: "$relativePath".');
    }
    final normalized = p.posix.normalize(slash);
    if (normalized == '.' ||
        normalized == '..' ||
        normalized.startsWith('../')) {
      throw FormatException(
        'Plugin $label escapes the package directory: "$relativePath".',
      );
    }
    return normalized;
  }

  /// Resolves [relativePath] inside [packageDir], throwing [FormatException]
  /// if it is absolute or escapes [packageDir].
  static String resolveContainedPath(
    String packageDir,
    String relativePath, {
    String label = 'path',
    p.Context? pathContext,
  }) {
    final ctx = pathContext ?? p.context;
    final normalizedRel = normalizeContainedRelativePath(
      relativePath,
      label: label,
    );
    final root = ctx.normalize(ctx.absolute(packageDir));
    final resolved = ctx.normalize(
      ctx.joinAll([root, ...normalizedRel.split('/')]),
    );
    if (!ctx.isWithin(root, resolved)) {
      throw FormatException(
        'Plugin $label escapes the package directory: "$relativePath".',
      );
    }
    return resolved;
  }

  static String _resolveEntry(
    Map<Object?, Object?> packageJson,
    Map<Object?, Object?> baocode, {
    String? packageDir,
    bool Function(String path)? fileExists,
  }) {
    if (_optionalNonEmpty(baocode['entry']) case final entry?) return entry;
    if (_exportDot(packageJson['exports']) case final entry?) return entry;
    if (_optionalNonEmpty(packageJson['main']) case final entry?) return entry;

    if (packageDir != null && fileExists != null) {
      for (final candidate in const ['./index.ts', './index.js']) {
        final full = resolveContainedPath(
          packageDir,
          candidate,
          label: 'entry',
        );
        if (fileExists(full)) return candidate;
      }
    }
    return './index.ts';
  }

  static String? _exportDot(Object? exports) {
    if (exports is String && exports.trim().isNotEmpty) return exports.trim();
    if (exports is! Map) return null;
    final dot = exports['.'];
    if (dot is String && dot.trim().isNotEmpty) return dot.trim();
    if (dot is Map) {
      return _exportCondition(dot);
    }
    // Single-entry conditional exports object without a '.' key.
    if (exports.containsKey('bun') ||
        exports.containsKey('import') ||
        exports.containsKey('default')) {
      return _exportCondition(exports);
    }
    return null;
  }

  static String? _exportCondition(Map<Object?, Object?> map) {
    for (final key in const ['bun', 'import', 'default']) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
      if (value is Map) {
        final nested = _exportCondition(value);
        if (nested != null) return nested;
      }
    }
    return null;
  }

  static PluginIconSpec? _validateIcon(
    PluginIconSpec? icon, {
    String? packageDir,
  }) {
    if (icon case FilePluginIcon(
      :final path,
      :final isSvg,
      :final darkRelativePath,
      :final monochrome,
    )) {
      final normalizedPath = normalizeContainedRelativePath(
        path,
        label: 'icon',
      );
      final normalizedDark = darkRelativePath == null
          ? null
          : normalizeContainedRelativePath(
              darkRelativePath,
              label: isSvg ? 'icon svgDark' : 'icon imageDark',
            );
      if (packageDir != null) {
        resolveContainedPath(packageDir, normalizedPath, label: 'icon');
        if (normalizedDark != null) {
          resolveContainedPath(
            packageDir,
            normalizedDark,
            label: isSvg ? 'icon svgDark' : 'icon imageDark',
          );
        }
      }
      return FilePluginIcon(
        normalizedPath,
        isSvg: isSvg,
        darkRelativePath: normalizedDark,
        monochrome: monochrome,
      );
    }
    return icon;
  }

  static bool _hasRuntimeDeps(Object? raw) {
    if (raw is! Map) return false;
    for (final key in raw.keys) {
      if (key is String && !hostProvidedPackages.contains(key)) {
        return true;
      }
    }
    return false;
  }
}

/// Reference to the GitHub issue backing discussion and feedback for a plugin.
@immutable
class PluginFeedbackRef {
  const PluginFeedbackRef({
    required this.owner,
    required this.repo,
    required this.number,
  });

  static final _segmentPattern = RegExp(r'^[A-Za-z0-9_.-]+$');

  final String owner;
  final String repo;
  final int number;

  Uri get htmlUrl => Uri.https('github.com', '/$owner/$repo/issues/$number');

  factory PluginFeedbackRef.fromJson(Map<Object?, Object?> json) {
    final owner = _optionalNonEmpty(json['owner']);
    final repo = _optionalNonEmpty(json['repo']);
    final rawNumber = json['number'];
    final number = rawNumber is int ? rawNumber : null;
    if (owner == null ||
        owner == '.' ||
        owner == '..' ||
        owner.startsWith('-') ||
        !_segmentPattern.hasMatch(owner) ||
        repo == null ||
        repo == '.' ||
        repo == '..' ||
        repo.startsWith('-') ||
        !_segmentPattern.hasMatch(repo) ||
        number == null ||
        number <= 0) {
      throw const FormatException(
        'feedbackIssue must include valid owner, repo, and positive issue number.',
      );
    }
    return PluginFeedbackRef(owner: owner, repo: repo, number: number);
  }

  static PluginFeedbackRef? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      return PluginFeedbackRef.fromJson(raw);
    } on FormatException {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    'owner': owner,
    'repo': repo,
    'number': number,
  };

  @override
  bool operator ==(Object other) =>
      other is PluginFeedbackRef &&
      other.owner == owner &&
      other.repo == repo &&
      other.number == number;

  @override
  int get hashCode => Object.hash(owner, repo, number);

  @override
  String toString() => '$owner/$repo#$number';
}

/// An entry in `catalog.json` or the community plugin index advertising a
/// kernel plugin.
class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.name,
    required this.label,
    required this.description,
    required this.source,
    this._localizedLabel,
    this._localizedDescription,
    this.remoteSource,
    this.icon,
    this.bundled = false,
    this.cli,
    this.tier,
    this.protocol,
    this.protocolMode = KernelPluginManifest.defaultProtocolMode,
    this.supportsRemote = false,
    this.usesAppModels = false,
    this.legacyKernelIds = const [],
    this.capabilities = const {},
    this.isCommunity = false,
    this.author,
    this.authorUrl,
    this.repository,
    this.version,
    this.commit,
    this.platforms = const [],
    this.readme,
    this.feedbackIssue,
    this.tags = const [],
  });

  factory CatalogEntry.fromJson(Map<Object?, Object?> json) {
    final id = _optionalNonEmpty(json['id']);
    final localizedLabel = LocalizedText.parse(json['label']);
    final source = _optionalNonEmpty(json['source']);
    if (id == null || localizedLabel.isEmpty || source == null) {
      throw const FormatException(
        'Catalog entry must include id, label, and source.',
      );
    }
    final localizedDescription = LocalizedText.parse(json['description']);
    final protocolMode = switch (_optionalNonEmpty(json['protocolMode'])) {
      final mode?
          when KernelPluginManifest.supportedProtocolModes.contains(mode) =>
        mode,
      _ => KernelPluginManifest.defaultProtocolMode,
    };
    final platforms = [
      for (final platform in (json['platforms'] as List?) ?? const [])
        if (platform is String && platform.trim().isNotEmpty)
          platform.trim().toLowerCase(),
    ];
    final tags = [
      for (final tag in (json['tags'] as List?) ?? const [])
        if (tag is String && tag.trim().isNotEmpty) tag.trim(),
    ];
    return CatalogEntry(
      id: id,
      name: _optionalNonEmpty(json['name']) ?? '@baocode/kernel-$id',
      label: localizedLabel.fallback,
      localizedLabel: localizedLabel,
      description: localizedDescription.fallback,
      localizedDescription: localizedDescription,
      icon: PluginIconSpec.fromJson(json['icon']),
      source: source,
      remoteSource: _optionalNonEmpty(json['remoteSource']),
      bundled: json['bundled'] == true,
      cli: switch (json['cli']) {
        final Map rawCli => PluginCliSpec.fromJson(rawCli),
        _ => null,
      },
      tier: switch (json['tier']) {
        final String t => t,
        final num n => '$n',
        _ => null,
      },
      protocol: _optionalNonEmpty(json['protocol']),
      protocolMode: protocolMode,
      supportsRemote: json['supportsRemote'] == true,
      usesAppModels: json['usesAppModels'] == true,
      legacyKernelIds: KernelPluginManifest._parseLegacyIds(
        json['legacyKernelIds'],
      ),
      capabilities: KernelPluginManifest.parseCapabilities(
        json['capabilities'],
      ),
      isCommunity: json['isCommunity'] == true,
      author: _optionalNonEmpty(json['author']),
      authorUrl: _optionalNonEmpty(json['authorUrl']),
      repository: _optionalNonEmpty(json['repository']),
      version: _optionalNonEmpty(json['version']),
      commit: _optionalNonEmpty(json['commit']),
      platforms: platforms.isEmpty ? const [] : List.unmodifiable(platforms),
      readme: LocalizedText.parseOptional(json['readme']),
      feedbackIssue: PluginFeedbackRef.tryFromJson(json['feedbackIssue']),
      tags: tags.isEmpty ? const [] : List.unmodifiable(tags),
    );
  }

  final String id;
  final String name;
  final String label;
  final String description;
  final LocalizedText? _localizedLabel;
  final LocalizedText? _localizedDescription;
  final PluginIconSpec? icon;
  final String source;
  final String? remoteSource;
  final bool bundled;
  final PluginCliSpec? cli;
  final String? tier;
  final String? protocol;
  final String protocolMode;
  final bool supportsRemote;
  final bool usesAppModels;
  final List<String> legacyKernelIds;
  final Set<KernelCapability> capabilities;
  final bool isCommunity;
  final String? author;
  final String? authorUrl;
  final String? repository;
  final String? version;
  final String? commit;
  final List<String> platforms;
  final LocalizedText? readme;
  final PluginFeedbackRef? feedbackIssue;
  final List<String> tags;

  LocalizedText get localizedLabel =>
      _localizedLabel ?? LocalizedText.plain(label);

  LocalizedText get localizedDescription =>
      _localizedDescription ?? LocalizedText.plain(description);

  String labelFor(String locale) => localizedLabel.resolve(locale);

  String descriptionFor(String locale) => localizedDescription.resolve(locale);

  /// Whether this entry supports the operating system name (`macos`,
  /// `windows`, `linux`). Empty [platforms] means all platforms.
  bool supportsPlatform(String operatingSystem) =>
      platforms.isEmpty ||
      platforms.contains(operatingSystem.trim().toLowerCase());

  /// Resolves the localized relative documentation path for [locale], or null
  /// when no readme is advertised.
  String? readmeFor(String locale) {
    final resolved = readme?.resolve(locale);
    return resolved == null || resolved.isEmpty ? null : resolved;
  }

  CatalogEntry copyWith({bool? isCommunity}) => CatalogEntry(
    id: id,
    name: name,
    label: label,
    description: description,
    source: source,
    localizedLabel: _localizedLabel,
    localizedDescription: _localizedDescription,
    remoteSource: remoteSource,
    icon: icon,
    bundled: bundled,
    cli: cli,
    tier: tier,
    protocol: protocol,
    protocolMode: protocolMode,
    supportsRemote: supportsRemote,
    usesAppModels: usesAppModels,
    legacyKernelIds: legacyKernelIds,
    capabilities: capabilities,
    isCommunity: isCommunity ?? this.isCommunity,
    author: author,
    authorUrl: authorUrl,
    repository: repository,
    version: version,
    commit: commit,
    platforms: platforms,
    readme: readme,
    feedbackIssue: feedbackIssue,
    tags: tags,
  );

  /// Non-bundled remote source used when updating a plugin initially installed
  /// from the bundled archive; null when only the bundled copy is known.
  String? get updateSource {
    if (remoteSource case final remote? when !remote.startsWith('bundled:')) {
      return remote;
    }
    if (!source.startsWith('bundled:')) return source;
    return null;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'label': localizedLabel.toJson(),
    'description': localizedDescription.toJson(),
    if (icon case final icon?) 'icon': icon.toJson(),
    'source': source,
    'remoteSource': ?remoteSource,
    if (bundled) 'bundled': true,
    if (cli case final cli?) 'cli': cli.toJson(),
    'tier': ?tier,
    'protocol': ?protocol,
    if (protocolMode != KernelPluginManifest.defaultProtocolMode)
      'protocolMode': protocolMode,
    if (supportsRemote) 'supportsRemote': true,
    if (usesAppModels) 'usesAppModels': true,
    if (legacyKernelIds.isNotEmpty) 'legacyKernelIds': legacyKernelIds,
    if (capabilities.isNotEmpty)
      'capabilities': [for (final cap in capabilities) cap.name],
    if (isCommunity) 'isCommunity': true,
    'author': ?author,
    'authorUrl': ?authorUrl,
    'repository': ?repository,
    'version': ?version,
    'commit': ?commit,
    if (platforms.isNotEmpty) 'platforms': platforms,
    if (readme case final readme?) 'readme': readme.toJson(),
    if (feedbackIssue case final issue?) 'feedbackIssue': issue.toJson(),
    if (tags.isNotEmpty) 'tags': tags,
  };

  /// Parses `catalog.json` (either a top-level list or `{"plugins": [...]}`).
  static List<CatalogEntry> parseList(Object? decoded) {
    final list = switch (decoded) {
      final List items => items,
      {'plugins': final List items} => items,
      {'kernels': final List items} => items,
      _ => const <Object?>[],
    };
    return [
      for (final item in list)
        if (item is Map) ?_tryParseEntry(item),
    ];
  }

  static CatalogEntry? _tryParseEntry(Map<Object?, Object?> item) {
    try {
      return CatalogEntry.fromJson(item);
    } on FormatException {
      return null;
    }
  }
}

/// Result returned by `plugin/checkHealth`.
class PluginHealthCheck {
  const PluginHealthCheck({
    required this.status,
    this.message,
    this.detail,
    this.installCommand,
    this.loginHint,
    this.version,
  });

  final KernelHealthStatus status;
  final String? message;
  final String? detail;
  final String? installCommand;
  final String? loginHint;
  final String? version;

  bool get isReady => status == KernelHealthStatus.ready;
}

/// Record stored in `<kernelsDir>/installed.json` for one installed plugin.
class InstalledPluginRecord {
  const InstalledPluginRecord({
    required this.id,
    required this.name,
    required this.version,
    required this.source,
    required this.enabled,
    required this.installedAt,
    required this.manifest,
    this.resolvedRef,
    this.linkedPath,
  });

  factory InstalledPluginRecord.fromJson(Map<Object?, Object?> json) {
    final id = _optionalNonEmpty(json['id']);
    final name = _optionalNonEmpty(json['name']);
    final source = _optionalNonEmpty(json['source']);
    final rawManifest = json['manifest'];
    if (id == null || name == null || source == null || rawManifest is! Map) {
      throw const FormatException('Invalid installed plugin record.');
    }
    final manifest = KernelPluginManifest.fromJson(rawManifest);
    final installedAt = switch (json['installedAt']) {
      final String iso =>
        DateTime.tryParse(iso) ?? DateTime.fromMillisecondsSinceEpoch(0),
      final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      _ => DateTime.fromMillisecondsSinceEpoch(0),
    };
    return InstalledPluginRecord(
      id: id,
      name: name,
      version: _optionalNonEmpty(json['version']) ?? manifest.version,
      source: source,
      resolvedRef: _optionalNonEmpty(json['resolvedRef']),
      enabled: json['enabled'] != false,
      linkedPath: _optionalNonEmpty(json['linkedPath']),
      installedAt: installedAt,
      manifest: manifest,
    );
  }

  final String id;
  final String name;
  final String version;
  final String source;
  final String? resolvedRef;
  final bool enabled;
  final String? linkedPath;
  final DateTime installedAt;
  final KernelPluginManifest manifest;

  bool get isLinked => linkedPath != null;

  InstalledPluginRecord copyWith({
    String? name,
    String? version,
    String? source,
    String? resolvedRef,
    bool clearResolvedRef = false,
    bool? enabled,
    String? linkedPath,
    bool clearLinkedPath = false,
    DateTime? installedAt,
    KernelPluginManifest? manifest,
  }) => InstalledPluginRecord(
    id: id,
    name: name ?? this.name,
    version: version ?? this.version,
    source: source ?? this.source,
    resolvedRef: clearResolvedRef ? null : (resolvedRef ?? this.resolvedRef),
    enabled: enabled ?? this.enabled,
    linkedPath: clearLinkedPath ? null : (linkedPath ?? this.linkedPath),
    installedAt: installedAt ?? this.installedAt,
    manifest: manifest ?? this.manifest,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'source': source,
    'resolvedRef': ?resolvedRef,
    'enabled': enabled,
    'linkedPath': ?linkedPath,
    'installedAt': installedAt.toUtc().toIso8601String(),
    'manifest': manifest.toJson(),
  };
}

String? _optionalNonEmpty(Object? raw) => switch (raw) {
  final String value when value.trim().isNotEmpty => value.trim(),
  _ => null,
};

/// Thrown when installing, updating, or uninstalling a kernel plugin fails.
class PluginInstallException implements Exception {
  const PluginInstallException(this.message, {this.detail});

  final String message;
  final String? detail;

  @override
  String toString() =>
      detail == null || detail!.isEmpty ? message : '$message\n$detail';
}
