import 'dart:convert';

import 'package:flutter/services.dart';

import '../../textmate/textmate_manifest.dart';
import '../vs/base/common/json.dart' as vs_json;
import '../vs/editor/common/languages/language_configuration.dart';
import '../vs/editor/common/languages/language_configuration_registry.dart';
import '../vs/editor/common/services/languages_registry.dart';
import 'language_assets.dart';
import 'language_overrides.dart';

/// Converts Monaco's exported `conf` object (`MonacoLanguage.configuration`,
/// with patterns already revived as [RegExp]) into a [LanguageConfiguration].
///
/// Accepts both shapes Monaco allows: `[open, close]` lists or
/// `{open, close, notIn}` maps for pairs, `notIn` as a string or list, and a
/// line comment as a string or `{comment, noIndent}`. Language packs may also
/// write VS Code's `language-configuration.json` forms: patterns as strings
/// or `{pattern, flags}` and `indentAction` by name. Malformed entries are
/// skipped rather than failing the whole configuration.
LanguageConfiguration languageConfigurationFromMonaco(
  Map<String, Object?> conf,
) {
  final comments = conf['comments'];
  final indentation = conf['indentationRules'];
  final folding = conf['folding'];
  return LanguageConfiguration(
    comments: comments is Map ? _comments(comments) : null,
    brackets: _pairs(conf['brackets']),
    wordPattern: _regExp(conf['wordPattern']),
    indentationRules: indentation is Map
        ? _indentationRules(indentation)
        : null,
    onEnterRules: _list(conf['onEnterRules'], _onEnterRule),
    autoClosingPairs: _list(conf['autoClosingPairs'], _autoClosingPair),
    surroundingPairs: _list(conf['surroundingPairs'], _surroundingPair),
    colorizedBracketPairs: _pairs(conf['colorizedBracketPairs']),
    autoCloseBefore: conf['autoCloseBefore'] as String?,
    folding: folding is Map ? _folding(folding) : null,
  );
}

/// The language configuration of [language], or null when it has none.
LanguageConfiguration? languageConfigurationOf(MonacoLanguage? language) {
  final conf = language?.configuration;
  return conf == null ? null : languageConfigurationFromMonaco(conf);
}

/// Loads the configuration for a file [path] (by filename, extension, or
/// [firstLine]); checks [MonacoLanguageAssets] (language packs and bundled
/// Monaco languages) first, then falls back to VS Code's bundled TextMate
/// `language-configuration.json` assets (such as `.vue`, `.toml`, `.jsonc`).
Future<LanguageConfiguration?> languageConfigurationForPath(
  String path, {
  String? firstLine,
  MonacoLanguageAssets assets = const MonacoLanguageAssets(),
}) async {
  final registration = await assets.registrationForPath(
    path,
    firstLine: firstLine,
  );
  if (registration != null) {
    return languageConfigurationOf(await assets.loadRegistered(registration.id));
  }
  final textMate = await TextMateLanguageResources.tryLoad(
    assets.bundle ?? rootBundle,
  );
  return textMate?.configurationForPath(path, firstLine: firstLine);
}

/// Loads the bundled TextMate language configuration for a VS Code
/// [languageId], or null when none is bundled for it.
Future<LanguageConfiguration?> languageConfigurationForLanguageId(
  String languageId, {
  AssetBundle? bundle,
}) async {
  final textMate = await TextMateLanguageResources.tryLoad(
    bundle ?? rootBundle,
  );
  return textMate?.configurationForLanguage(languageId);
}

/// Bundled TextMate manifest, VS Code [LanguagesRegistry], and cached
/// `language-configuration.json` entries for one [AssetBundle].
class TextMateLanguageResources {
  TextMateLanguageResources._(this.bundle, this.manifest, this.registry);

  // Store loaded instances rather than futures: a future completes in the
  // zone that created it, which may be gone in widget tests.
  static final Map<AssetBundle, TextMateLanguageResources> _loaded = {};

  /// Loads (and caches per [bundle]) the bundled TextMate manifest and
  /// language registry.
  static Future<TextMateLanguageResources> load(AssetBundle bundle) async {
    if (_loaded[bundle] case final existing?) return existing;
    final loaded = await _load(bundle);
    return _loaded[bundle] ??= loaded;
  }

  /// Like [load], returning null when [bundle] does not include the TextMate
  /// manifest (for example, a minimal synthetic test bundle).
  static Future<TextMateLanguageResources?> tryLoad(AssetBundle bundle) async {
    if (_loaded[bundle] case final existing?) return existing;
    try {
      return await load(bundle);
    } on Object {
      return null;
    }
  }

  static Future<TextMateLanguageResources> _load(AssetBundle bundle) async {
    final manifest = await TextMateManifest.load(
      (path) => _readTextMateAsset(bundle, path),
    );
    final registry = LanguagesRegistry()
      ..setDynamicLanguages([
        // Without an extension: plaintext, which `ModesRegistry` registers.
        for (final language in manifest.languages)
          if (language.extension != null)
            ILanguageExtensionPoint(
              id: language.id,
              extensions: language.extensions,
              filenames: language.filenames,
              filenamePatterns: language.filenamePatterns,
              firstLine: language.firstLine,
              // `aliases: []` hides a language's name; absent does not.
              aliases: language.hasAliases ? language.aliases : null,
              mimetypes: language.mimetypes,
              configuration: language.configuration,
            ),
      ]);
    return TextMateLanguageResources._(bundle, manifest, registry);
  }

  final AssetBundle bundle;
  final TextMateManifest manifest;
  final LanguagesRegistry registry;

  final Map<String, LanguageConfiguration?> _byPath = {};
  final Map<String, CommentsConfiguration?> _commentsByLanguage = {};

  /// Loads and caches the bundled `language-configuration.json` for
  /// [languageId], or null when the language declares none.
  Future<LanguageConfiguration?> configurationForLanguage(
    String languageId,
  ) async {
    final configPath = registry.getConfigurationFiles(languageId).firstOrNull;
    if (configPath == null) {
      _commentsByLanguage[languageId] = null;
      return null;
    }
    final LanguageConfiguration? config;
    if (_byPath.containsKey(configPath)) {
      config = _byPath[configPath];
    } else {
      final raw = vs_json.parse(await _readTextMateAsset(bundle, configPath));
      config = raw is Map
          ? languageConfigurationFromMonaco(raw.cast<String, Object?>())
          : null;
      _byPath[configPath] = config;
    }
    _commentsByLanguage[languageId] = config == null
        ? null
        : ResolvedLanguageConfiguration(config).comments;
    return config;
  }

  /// Resolves the language of [path] (respecting [EditorLanguageOverrides])
  /// and loads its bundled `language-configuration.json`.
  Future<LanguageConfiguration?> configurationForPath(
    String path, {
    String? firstLine,
  }) async {
    final languageId =
        EditorLanguageOverrides.instance.of(path) ??
        registry
            .guessLanguageIdByFilepathOrFirstLine(_uriForPath(path), firstLine)
            .firstOrNull;
    if (languageId == null) return null;
    return configurationForLanguage(languageId);
  }

  /// Preloads [CommentsConfiguration] for every language in [languageIds]
  /// so [cachedComments] can answer synchronously during comment commands.
  Future<void> preloadComments(Iterable<String> languageIds) async {
    final missing = {
      for (final id in languageIds)
        if (!_commentsByLanguage.containsKey(id)) id,
    };
    if (missing.isEmpty) return;
    await Future.wait([
      for (final id in missing) configurationForLanguage(id),
    ]);
  }

  /// Synchronously returns the cached comments configuration of [languageId]
  /// after [preloadComments] or [configurationForLanguage] has loaded it.
  CommentsConfiguration? cachedComments(String languageId) =>
      _commentsByLanguage[languageId];
}

Future<String> _readTextMateAsset(AssetBundle bundle, String path) async {
  final data = await bundle.load('$textMateAssetRoot/$path');
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  final text = utf8.decode(bytes, allowMalformed: true);
  return text.startsWith('\uFEFF') ? text.substring(1) : text;
}

Uri? _uriForPath(String path) {
  if (path.isEmpty) return null;
  try {
    return Uri.file(path);
  } on Object {
    return Uri.tryParse(path);
  }
}

CommentRule _comments(Map<Object?, Object?> map) {
  final line = map['lineComment'];
  final block = map['blockComment'];
  LineCommentConfig? lineComment;
  if (line is String && line.isNotEmpty) {
    lineComment = LineCommentConfig(line);
  } else if (line is Map && line['comment'] is String) {
    lineComment = LineCommentConfig(
      line['comment'] as String,
      noIndent: line['noIndent'] == true,
    );
  }
  return CommentRule(lineComment: lineComment, blockComment: _pair(block));
}

CharacterPair? _pair(Object? value) {
  if (value is List &&
      value.length == 2 &&
      value[0] is String &&
      value[1] is String) {
    return (value[0] as String, value[1] as String);
  }
  if (value is Map && value['open'] is String && value['close'] is String) {
    return (value['open'] as String, value['close'] as String);
  }
  return null;
}

List<CharacterPair>? _pairs(Object? value) => _list(value, _pair);

List<T>? _list<T>(Object? value, T? Function(Object?) convert) {
  if (value is! List) return null;
  return [for (final item in value) ?convert(item)];
}

AutoClosingPairConditional? _autoClosingPair(Object? value) {
  final pair = _pair(value);
  if (pair == null || pair.$1.isEmpty || pair.$2.isEmpty) return null;
  final notIn = value is Map ? value['notIn'] : null;
  return AutoClosingPairConditional(
    pair.$1,
    pair.$2,
    notIn: switch (notIn) {
      final String scope => [scope],
      final List<Object?> scopes => scopes.whereType<String>().toList(),
      _ => null,
    },
  );
}

AutoClosingPair? _surroundingPair(Object? value) {
  final pair = _pair(value);
  if (pair == null || pair.$1.isEmpty || pair.$2.isEmpty) return null;
  return AutoClosingPair(pair.$1, pair.$2);
}

/// A revived [RegExp], a pattern string, or VS Code's
/// `{ "pattern": …, "flags": … }` (language packs may use either); an
/// invalid pattern reads as none.
RegExp? _regExp(Object? value) {
  try {
    return switch (value) {
      final RegExp regExp => regExp,
      final String pattern => RegExp(pattern),
      {'pattern': final String pattern} => RegExp(
        pattern,
        caseSensitive: !'${value['flags'] ?? ''}'.contains('i'),
        multiLine: '${value['flags'] ?? ''}'.contains('m'),
        unicode: '${value['flags'] ?? ''}'.contains('u'),
        dotAll: '${value['flags'] ?? ''}'.contains('s'),
      ),
      _ => null,
    };
  } on FormatException {
    return null;
  }
}

IndentationRule? _indentationRules(Map<Object?, Object?> map) {
  final decrease = _regExp(map['decreaseIndentPattern']);
  final increase = _regExp(map['increaseIndentPattern']);
  if (decrease == null || increase == null) return null;
  return IndentationRule(
    decreaseIndentPattern: decrease,
    increaseIndentPattern: increase,
    indentNextLinePattern: _regExp(map['indentNextLinePattern']),
    unIndentedLinePattern: _regExp(map['unIndentedLinePattern']),
  );
}

OnEnterRule? _onEnterRule(Object? value) {
  if (value is! Map) return null;
  final before = _regExp(value['beforeText']);
  final action = value['action'];
  if (before == null || action is! Map) return null;
  // Monaco's enum value, or VS Code's name for it (`indentOutdent`).
  final indentAction = switch (action['indentAction']) {
    final int indent when indent >= 0 && indent < 4 =>
      IndentAction.values[indent],
    final String name => IndentAction.values.firstWhere(
      (value) => value.name.toLowerCase() == name.toLowerCase(),
      orElse: () => IndentAction.none,
    ),
    _ => IndentAction.none,
  };
  return OnEnterRule(
    beforeText: before,
    afterText: _regExp(value['afterText']),
    previousLineText: _regExp(value['previousLineText']),
    action: EnterAction(
      indentAction,
      appendText: action['appendText'] as String?,
      removeText: action['removeText'] as int?,
    ),
  );
}

FoldingRules _folding(Map<Object?, Object?> map) {
  final markers = map['markers'];
  FoldingMarkers? folding;
  if (markers is Map) {
    final start = _regExp(markers['start']);
    final end = _regExp(markers['end']);
    if (start != null && end != null) folding = FoldingMarkers(start, end);
  }
  return FoldingRules(offSide: map['offSide'] == true, markers: folding);
}
