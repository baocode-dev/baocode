// The editor's TextMate highlighting on the UI isolate: VS Code's language
// detection and color theme, each document's tokens as the worker
// (textmate_worker.dart) sends them, and the spans the editor paints. It
// never tokenizes; the worker does, off this isolate.
//
// Upstream, this is `TextMateTokenizationFeature` (grammars, theme, color
// map), `TextMateWorkerTokenizerController` (a model's side of the worker:
// changes the worker has not seen yet, tokens of older versions) and the text
// model's `ContiguousTokensStore`, at VS Code
// 6a598d4a13031703d483d103c1d934a36ad27971. See PORTING.md for how they map.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../monaco/flutter/document_snapshot.dart';
import '../monaco/flutter/language_assets.dart';
import '../monaco/flutter/language_configuration_assets.dart';
import '../monaco/flutter/language_overrides.dart';
import '../monaco/flutter/monaco_syntax.dart';
import '../monaco/flutter/theme_assets.dart';
import '../monaco/vs/base/common/color.dart' as vs;
import '../monaco/vs/editor/common/core/misc/eol_counter.dart';
import '../monaco/vs/editor/common/encoded_token_attributes.dart'
    show LanguageId, MetadataConsts, TokenMetadata;
import '../monaco/vs/editor/common/languages/language_configuration_registry.dart'
    show CommentsConfiguration;
import '../monaco/vs/editor/common/services/languages_registry.dart';
import '../monaco/vs/editor/common/tokens/contiguous_tokens_store.dart';
import '../monaco/vs/editor/common/tokens/line_tokens.dart';
import '../monaco/vs/platform/theme/common/theme.dart';
import '../monaco/vs/workbench/services/text_mate/browser/text_mate_tokenization_feature_impl.dart';
import '../monaco/vs/workbench/services/text_mate/common/tm_scope_registry.dart';
import '../monaco/vs/workbench/services/themes/common/color_theme_data.dart';
import 'textmate_manifest.dart';
import 'textmate_worker.dart';

/// How editors start their TextMate worker: in a background isolate. Widget
/// tests run it in their own isolate instead ([TextMateInProcessWorker]),
/// since other isolates do not follow their fake clock.
Future<TextMateWorkerChannel?> Function() textMateWorkerLauncher =
    spawnTextMateWorker;

/// VS Code language ids and common fence aliases of languages Monaco's
/// Monarch grammars (the fallback) know by another id, as by the files each
/// claims.
const Map<String, String> _monarchLanguageIds = {
  'shellscript': 'shell',
  'bash': 'shell',
  'zsh': 'shell',
  'javascriptreact': 'javascript',
  'jsx': 'javascript',
  'typescriptreact': 'typescript',
  'tsx': 'typescript',
  'properties': 'ini',
  'dockercompose': 'yaml',
  'cuda-cpp': 'cpp',
  'jade': 'pug',
  'kt': 'kotlin',
  'kts': 'kotlin',
};

/// The Monarch language for a VS Code language id (or any other language
/// name, unchanged): for code named by its VS Code language, such as the
/// editor's, when Monarch colors it.
String monarchLanguageIdFor(String language) =>
    _monarchLanguageIds[language.trim().toLowerCase()] ?? language;

/// A color theme as the editor paints it.
class TextMateEditorTheme {
  TextMateEditorTheme._(
    this.data,
    this.background,
    this.foreground,
    this._colors,
  );

  factory TextMateEditorTheme(ColorThemeData data) => TextMateEditorTheme._(
    data,
    _color(data.getColor(editorBackground)!),
    _color(data.getColor(editorForeground)!),
    [
      for (final color in data.tokenColorMap)
        color == null ? null : _color(vs.Color.fromHex(color)),
    ],
  );

  final ColorThemeData data;

  /// Whether the worker tokenizes the same with [other]: the rules and the
  /// color map `_updateTheme` compares.
  bool sameTokenTheme(TextMateEditorTheme other) =>
      listEquals(data.tokenColorMap, other.data.tokenColorMap) &&
      _rules(data) == _rules(other.data);

  static String _rules(ColorThemeData data) => jsonEncode([
    for (final rule in data.tokenColors)
      [
        rule.scope,
        rule.settings.foreground,
        rule.settings.background,
        rule.settings.fontStyle,
      ],
  ]);

  /// `editor.background`.
  final Color background;

  /// `editor.foreground`.
  final Color foreground;

  /// `tokenColorMap`, by color id.
  final List<Color?> _colors;
  final Map<int, TextStyle> _styles = {};

  /// The style of a token: its `mtk<foreground>` class and the `mtki`,
  /// `mtkb`, `mtku` and `mtks` font style classes
  /// (`TokenMetadata.getClassNameFromMetadata`), as the editor's CSS
  /// renders them. Token backgrounds are not rendered, as in VS Code.
  TextStyle styleOf(int metadata) {
    final foreground = TokenMetadata.getForeground(metadata);
    final fontStyle =
        (metadata & MetadataConsts.fontStyleMask) >>>
        MetadataConsts.fontStyleOffset;
    return _styles[(foreground << 4) | fontStyle] ??= TextStyle(
      color: foreground < _colors.length ? _colors[foreground] : null,
      fontStyle: metadata & MetadataConsts.italicMask != 0
          ? FontStyle.italic
          : null,
      fontWeight: metadata & MetadataConsts.boldMask != 0
          ? FontWeight.bold
          : null,
      decoration: TextDecoration.combine([
        if (metadata & MetadataConsts.underlineMask != 0)
          TextDecoration.underline,
        if (metadata & MetadataConsts.strikethroughMask != 0)
          TextDecoration.lineThrough,
      ]),
    );
  }

  static Color _color(vs.Color color) => Color.fromARGB(
    (color.rgba.a * 255).round(),
    color.rgba.r,
    color.rgba.g,
    color.rgba.b,
  );

  /// The spans of [text] from its end-offset [tokens]
  /// (`LineTokens.convertToEndOffset`), adjacent tokens of one style merged.
  List<TextSpan> spans(String text, Uint32List tokens) {
    final spans = <TextSpan>[];
    var start = 0;
    var end = 0;
    TextStyle? style;
    for (var i = 0; i < tokens.length && end < text.length; i += 2) {
      final tokenEnd = i + 2 >= tokens.length || tokens[i] > text.length
          ? text.length
          : tokens[i];
      if (tokenEnd <= end) continue;
      final tokenStyle = styleOf(tokens[i + 1]);
      if (!identical(tokenStyle, style)) {
        if (end > start) {
          spans.add(TextSpan(text: text.substring(start, end), style: style));
        }
        start = end;
        style = tokenStyle;
      }
      end = tokenEnd;
    }
    if (end > start) {
      spans.add(TextSpan(text: text.substring(start, end), style: style));
    }
    if (end < text.length) spans.add(TextSpan(text: text.substring(end)));
    return List.unmodifiable(spans);
  }
}

/// A file under [textMateAssetRoot], undecoded: `loadString` decodes large
/// files in another isolate, and grammars are decoded by the worker.
Future<Uint8List> _readAsset(AssetBundle bundle, String path) async {
  final data = await bundle.load('$textMateAssetRoot/$path');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// What the editor needs from the bundled extensions: VS Code's languages
/// and the grammars as `TextMateTokenizationFeature` validates them. Loaded
/// once per asset bundle.
class _Resources {
  _Resources(this.languages, this.grammars, this._maxTokenizationLineLength)
    : grammarLanguages = {for (final grammar in grammars) ?grammar.language};

  // The resources, not a future of them: a future answers in the zone it
  // was made in, which may be gone (a widget test's fake async zone).
  static final Map<AssetBundle, _Resources> _loaded = {};

  static Future<_Resources> load(AssetBundle bundle) async =>
      _loaded[bundle] ??= await _load(bundle);

  static Future<_Resources> _load(AssetBundle bundle) async {
    final languages = await TextMateLanguageResources.load(bundle);
    final manifest = languages.manifest;
    final registry = languages.registry;
    final grammars = [
      for (final grammar in manifest.grammars)
        ?validateGrammarDefinition(
          grammar,
          isRegisteredLanguageId: registry.isRegisteredLanguageId,
          encodeLanguageId: registry.languageIdCodec.encodeLanguageId,
          sourceExtensionId: 'vscode.${grammar.extension}',
        ),
    ];
    return _Resources(
      languages,
      grammars,
      manifest.maxTokenizationLineLengthOf,
    );
  }

  final TextMateLanguageResources languages;
  LanguagesRegistry get registry => languages.registry;
  final int? Function(String languageId) _maxTokenizationLineLength;

  /// `editor.maxTokenizationLineLength` for [languageId]: the default, or
  /// what an extension's `configurationDefaults` sets for the language.
  int maxTokenizationLineLengthOf(String languageId) =>
      _maxTokenizationLineLength(languageId) ?? maxTokenizationLineLength;
  final List<IValidGrammarDefinition> grammars;

  /// `TMGrammarFactory.has`: the languages with a grammar.
  final Set<String> grammarLanguages;
}

/// A running worker with the resources it was given, for the
/// [TextMateSyntax]es using it.
class _Runtime {
  _Runtime(
    this.bundle,
    this.resources,
    this.channel,
    this.theme,
    List<IValidGrammarDefinition> grammars,
  ) {
    _subscription = channel.responses.listen(_onResponse);
    channel
      ..send(TextMateInit(grammars))
      ..send(
        TextMateSetTheme(toRawTheme(theme.data), theme.data.tokenColorMap),
      );
  }

  final AssetBundle bundle;
  final _Resources resources;

  /// The syntaxes using it: it stops as the last one is done with it.
  final Set<TextMateSyntax> users = {};
  bool disposed = false;

  /// Its key in [TextMateSyntax._shared], when shared.
  Object? sharedKey;

  /// The theme the worker tokenizes with.
  TextMateEditorTheme theme;
  final TextMateWorkerChannel channel;
  late final StreamSubscription<TextMateResponse> _subscription;
  final Map<int, TextMateDocument> documents = {};
  final Map<int, Completer<List<Uint32List>?>> colorizing = {};
  int _nextDocument = 0;
  int _nextColorize = 0;

  void _onResponse(TextMateResponse response) {
    switch (response) {
      case TextMateReadFile(:final requestId, :final path):
        _readAsset(bundle, path).then(
          (bytes) => channel.send(TextMateFileContent(requestId, bytes)),
          onError: (Object error) =>
              channel.send(TextMateFileContent(requestId, null, '$error')),
        );
      case TextMateTokens():
        documents[response.documentId]?._acceptTokens(response);
      case TextMateNoGrammar(:final documentId, :final versionId):
        documents[documentId]?._acceptNoGrammar(versionId);
      case TextMateColorized(:final requestId, :final lines):
        colorizing.remove(requestId)?.complete(lines);
      case TextMateWorkerError(:final message):
        TextMateSyntax._reportError(message);
    }
  }

  /// `_updateTheme`: the worker's grammars take [next]'s rules, and every
  /// document is tokenized again (`TokenizationRegistry.setColorMap` resets
  /// every model's tokenization).
  void setTheme(TextMateEditorTheme next) {
    theme = next;
    channel.send(
      TextMateSetTheme(toRawTheme(next.data), next.data.tokenColorMap),
    );
    for (final document in documents.values.toList()) {
      document._retheme();
    }
  }

  /// [syntax] is done with it: its documents are closed, and the worker
  /// stops if no other syntax uses it.
  void release(TextMateSyntax syntax) {
    users.remove(syntax);
    if (users.isEmpty) {
      dispose();
      return;
    }
    for (final document in documents.values.toList()) {
      if (document._owner == syntax) document._close();
    }
  }

  void dispose() {
    disposed = true;
    if (sharedKey case final key?) TextMateSyntax._shared.remove(key);
    for (final document in documents.values.toList()) {
      document._detach();
    }
    documents.clear();
    for (final request in colorizing.values) {
      request.complete(null);
    }
    colorizing.clear();
    unawaited(_subscription.cancel());
    channel.dispose();
  }
}

/// Where [TextMateSyntax] gets the color theme it paints with, and word
/// when it changes: what VS Code's `IWorkbenchThemeService` gives an
/// editor. An app's workbench theme implements it.
abstract interface class TextMateThemeSource implements Listenable {
  /// The theme in use. One restored from storage has its rules; one whose
  /// [ColorThemeData.settingsId] starts with `__` has not read its file
  /// yet ([loadedColorTheme]).
  ColorThemeData get colorTheme;

  /// [colorTheme], its file read.
  Future<ColorThemeData> loadedColorTheme();
}

/// TextMate highlighting for one editor: VS Code's grammars and theme, with
/// tokenization in a worker. Unavailable (every method answers null) on the
/// web, where the native Oniguruma library does not load, or without the
/// assets; the editor highlights with Monarch then. [colorize] and
/// [colorizeForPath] fall back to Monarch themselves, for the languages no
/// TextMate grammar covers.
class TextMateSyntax {
  TextMateSyntax({
    AssetBundle? bundle,
    MonacoLanguageAssets? monarch,
    required this._themes,
    Future<TextMateWorkerChannel?> Function()? launch,
  }) : _bundle = bundle ?? rootBundle,
       _monarch = monarch ?? MonacoLanguageAssets(bundle: bundle),
       _launch = launch ?? textMateWorkerLauncher {
    _themes.addListener(_colorThemeChanged);
  }

  final AssetBundle _bundle;
  final MonacoLanguageAssets _monarch;
  final Future<TextMateWorkerChannel?> Function() _launch;

  /// The workbench theme, which the editor paints with.
  final TextMateThemeSource _themes;

  Future<_Runtime?>? _runtime;
  _Runtime? _started;
  bool _disposed = false;

  /// The workers syntaxes share, by their bundle, themes, launcher and zone
  /// (a worker answers in the zone it was started in): one set of compiled
  /// grammars for every editor, where each of its own would have its own
  /// (Oniguruma's TypeScript alone is some 40MB). A syntax with contributed
  /// grammars has a worker of its own.
  static final Map<Object, Future<_Runtime?>> _shared = {};

  /// The theme the editor paints with; null until TextMate is available.
  ValueListenable<TextMateEditorTheme?> get editorTheme => _editorTheme;
  final ValueNotifier<TextMateEditorTheme?> _editorTheme = ValueNotifier(null);

  /// The grammars extensions contributed, as `contributes.grammars`
  /// validated them. They join the bundled ones.
  final List<IValidGrammarDefinition> _contributedGrammars = [];

  /// Grammars an extension contributed (VS Code's
  /// `TextMateTokenizationService.registerGrammarDefinitions`), so files of
  /// languages the bundled grammars do not cover are highlighted too.
  ///
  /// A grammar added after the runtime started is sent to the worker as a
  /// whole new set; documents tokenize again from the start.
  void addGrammars(
    Iterable<IValidGrammarDefinition> grammars, {
    String? sourceExtensionId,
  }) {
    if (grammars.isEmpty) return;
    _contributedGrammars.addAll(
      sourceExtensionId == null
          ? grammars
          : [
              for (final grammar in grammars)
                IValidGrammarDefinition(
                  location: grammar.location,
                  language: grammar.language,
                  scopeName: grammar.scopeName,
                  embeddedLanguages: grammar.embeddedLanguages,
                  tokenTypes: grammar.tokenTypes,
                  injectTo: grammar.injectTo,
                  balancedBracketSelectors: grammar.balancedBracketSelectors,
                  unbalancedBracketSelectors:
                      grammar.unbalancedBracketSelectors,
                  sourceExtensionId: sourceExtensionId,
                ),
            ],
    );
    _restartForGrammars();
  }

  /// Replaces the contributed grammars [sourceExtensionId] added.
  void removeGrammarsOf(String sourceExtensionId) {
    final before = _contributedGrammars.length;
    _contributedGrammars.removeWhere(
      (grammar) => grammar.sourceExtensionId == sourceExtensionId,
    );
    if (_contributedGrammars.length != before) _restartForGrammars();
  }

  /// Every grammar the worker has: the bundle's, then the contributions.
  List<IValidGrammarDefinition> _allGrammars(_Resources resources) => [
    ...resources.grammars,
    ..._contributedGrammars,
  ];

  void _restartForGrammars() {
    final started = _started;
    if (started == null) return;
    // The worker took its grammars at init; a new set means a new runtime.
    final theme = started.theme;
    _release();
    unawaited(
      _ready().then((runtime) {
        if (runtime != null) runtime.setTheme(theme);
      }),
    );
    _editorTheme.value = null;
  }

  Future<_Runtime?> _ready() => _runtime ??= _acquire();

  /// The shared worker (see [_shared]), or one of its own; null when
  /// TextMate is unavailable.
  Future<_Runtime?> _acquire() async {
    final key = _contributedGrammars.isEmpty
        ? (_bundle, _themes, _launch, Zone.current)
        : null;
    while (true) {
      final starting = key == null ? _start() : (_shared[key] ??= _start());
      final runtime = await starting;
      if (runtime == null || runtime.disposed) {
        // Unavailable, to be tried again by the next syntax; or stopped as
        // its last syntax went while it started.
        if (key != null && identical(_shared[key], starting)) {
          _shared.remove(key);
        }
        if (runtime == null) return null;
        continue;
      }
      runtime.sharedKey = key;
      if (_disposed) {
        if (runtime.users.isEmpty) runtime.dispose();
        return null;
      }
      runtime.users.add(this);
      _started = runtime;
      _editorTheme.value = runtime.theme;
      _colorThemeChanged();
      return runtime;
    }
  }

  /// Done with the worker: its documents closed, and the worker stopped if
  /// no other syntax uses it.
  void _release() {
    final runtime = _started;
    _started = null;
    _runtime = null;
    runtime?.release(this);
  }

  Future<_Runtime?> _start() async {
    final _Resources resources;
    final TextMateWorkerChannel? channel;
    final ColorThemeData colorTheme;
    try {
      resources = await _Resources.load(_bundle);
      // A theme restored from storage has its rules; the first time, the
      // default theme's file is read first.
      colorTheme = _themes.colorTheme.settingsId.startsWith('__')
          ? await _themes.loadedColorTheme()
          : _themes.colorTheme;
      channel = await _launch();
    } catch (error, stack) {
      _reportError(error, stack);
      return null;
    }
    if (channel == null) return null;
    return _Runtime(
      _bundle,
      resources,
      channel,
      TextMateEditorTheme(colorTheme),
      _allGrammars(resources),
    );
  }

  void _colorThemeChanged() {
    final runtime = _started;
    if (runtime == null || _disposed) return;
    final colorTheme = _themes.colorTheme;
    if (identical(colorTheme, runtime.theme.data)) {
      // Another syntax on the worker had it first.
      _editorTheme.value = runtime.theme;
      return;
    }
    final next = TextMateEditorTheme(colorTheme);
    if (next.sameTokenTheme(runtime.theme)) {
      runtime.theme = next;
    } else {
      runtime.setTheme(next);
    }
    _editorTheme.value = next;
  }

  static void _reportError(Object error, [StackTrace? stack]) =>
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'TextMate highlighting',
        ),
      );

  /// The theme, once TextMate is known to be available.
  Future<TextMateEditorTheme?> get theme async => (await _ready())?.theme;

  /// Registers VS Code's bundled languages (their file associations, which
  /// `getLanguageIds` answers from), as the editor's first use does.
  static Future<void> loadLanguages({AssetBundle? bundle}) =>
      _Resources.load(bundle ?? rootBundle);

  Future<({String? textMateId, String? monarchId})> _resolvePath(
    String path, {
    String? firstLine,
  }) async {
    final runtime = await _ready();
    if (_disposed) return (textMateId: null, monarchId: null);
    final monarch = await _monarch.registrationForPath(
      path,
      firstLine: firstLine,
    );
    if (_disposed) return (textMateId: null, monarchId: null);
    if (runtime == null) {
      return (textMateId: null, monarchId: monarch?.id);
    }
    if (monarch != null &&
        monarch.assetId.startsWith(MonacoLanguageAssets.packAssetPrefix)) {
      return (textMateId: null, monarchId: monarch.id);
    }
    final languageId =
        EditorLanguageOverrides.instance.of(path) ??
        runtime.resources.registry
            .guessLanguageIdByFilepathOrFirstLine(Uri.file(path), firstLine)
            .firstOrNull;
    if (languageId == null ||
        !runtime.resources.grammarLanguages.contains(languageId)) {
      return (textMateId: null, monarchId: monarch?.id);
    }
    await _preloadComments(runtime, languageId);
    if (_disposed) return (textMateId: null, monarchId: null);
    return (textMateId: languageId, monarchId: null);
  }

  /// The VS Code language of the file at [path]
  /// (`guessLanguageIdByFilepathOrFirstLine`) when a grammar highlights it;
  /// null when Monarch does: a language pack's Monarch grammar claims the
  /// file, or VS Code has no grammar for it.
  Future<String?> languageIdForPath(String path, {String? firstLine}) async =>
      (await _resolvePath(path, firstLine: firstLine)).textMateId;

  Future<void> _preloadComments(_Runtime runtime, String languageId) {
    final ids = <String>{languageId};
    final grammar = runtime.resources.languages.manifest.grammarForLanguage(
      languageId,
    );
    if (grammar?.embeddedLanguages case final embedded?) {
      ids.addAll(embedded.values);
    }
    for (final contributed in _contributedGrammars) {
      if (contributed.language == languageId) {
        for (final encoded in contributed.embeddedLanguages.values) {
          ids.add(
            runtime.resources.registry.languageIdCodec.decodeLanguageId(
              encoded,
            ),
          );
        }
      }
    }
    return runtime.resources.languages.preloadComments(ids);
  }

  /// Monarch highlighting for what TextMate has no grammar for: the
  /// service holds the tokenizers, the themes are the built-in ones of the
  /// workbench theme's type, as the editor's Monarch fallback paints with.
  MonacoSyntaxService? _monarchService;
  final Map<ThemeTypeSelector, Future<MonacoBuiltinTheme?>> _monarchThemes = {};

  /// Monaco's built-in theme of the workbench theme's type; gone from the
  /// cache when it fails, to be tried again.
  Future<MonacoBuiltinTheme?> _monarchTheme() {
    final selector = getThemeTypeSelector(_themes.colorTheme.type);
    return _monarchThemes.putIfAbsent(selector, () async {
      try {
        return await MonacoThemeAssets(bundle: _bundle).load(selector.value);
      } catch (error, stack) {
        _monarchThemes.remove(selector);
        _reportError(error, stack);
        return null;
      }
    });
  }

  /// [code] in the language named [language] with Monarch, in the built-in
  /// theme's colors; null when Monarch has no grammar by that name.
  Future<List<List<TextSpan>>?> _colorizeMonarch(
    String language,
    String code, {
    bool resolvedId = false,
  }) async {
    if (_disposed) return null;
    final theme = await _monarchTheme();
    if (_disposed || theme == null) return null;
    final service = _monarchService ??= MonacoSyntaxService(assets: _monarch);
    final spans = resolvedId
        ? await service.colorizeLanguage(language, code, theme.styleForToken)
        : await service.colorize(language, code, theme.styleForToken);
    return _disposed ? null : spans;
  }

  static String? _firstLineOf(String code) {
    if (code.isEmpty) return null;
    final end = code.indexOf('\n');
    final line = end == -1 ? code : code.substring(0, end);
    final trimmed = line.endsWith('\r')
        ? line.substring(0, line.length - 1)
        : line;
    return trimmed.startsWith('\uFEFF') ? trimmed.substring(1) : trimmed;
  }

  /// [code], from the file at [path], in its language a line at a time:
  /// TextMate's where a grammar highlights the file, Monarch's where none
  /// does (a language pack's grammar, or a language VS Code has no grammar
  /// for, such as Kotlin); null when neither knows the file.
  ///
  /// Unlike [languageIdForPath] — the editor's pick, null for the files it
  /// highlights with Monarch itself — a null answer here is only no
  /// highlighting, for a file no grammar claims.
  Future<List<List<TextSpan>>?> colorizeForPath(
    String path,
    String code, {
    String? firstLine,
  }) async {
    if (_disposed) return null;
    final resolved = await _resolvePath(
      path,
      firstLine: firstLine ?? _firstLineOf(code),
    );
    if (_disposed) return null;
    if (resolved.textMateId case final id?) return colorize(id, code);
    if (resolved.monarchId case final id?) {
      return _colorizeMonarch(id, code, resolvedId: true);
    }
    return null;
  }

  /// How token metadata numbers languages (`LanguageIdCodec`), once
  /// TextMate is available.
  @visibleForTesting
  Future<ILanguageIdCodec?> get languageIdCodec async =>
      (await _ready())?.resources.registry.languageIdCodec;

  /// Starts highlighting [snapshot] as [languageId] (from
  /// [languageIdForPath]); null until TextMate is available.
  TextMateDocument? open(String languageId, DocumentSnapshot snapshot) {
    final runtime = _started;
    if (runtime == null || _disposed) return null;
    unawaited(_preloadComments(runtime, languageId));
    final document = TextMateDocument._(
      this,
      runtime,
      runtime._nextDocument++,
      languageId,
      snapshot,
    );
    return document;
  }

  static final _phpOpenTag = RegExp(r'<\?(?:php\b|=)', caseSensitive: false);
  static final _shortPhpOpenTag = RegExp(
    r'^\s*<\?(?!xml\b)',
    caseSensitive: false,
  );
  static final _htmlStart = RegExp(
    r'^\s*<(?:!doctype\b|[a-z][a-z0-9-]*[\s>/])',
    caseSensitive: false,
  );

  /// TextMate scope override for standalone code blocks whose language maps
  /// to an HTML-wrapper grammar by default: VS Code's `php` language maps to
  /// `text.html.php` (which ignores code outside `<?php` / `<?=` / `<?`), so
  /// bare PHP snippets without a PHP open tag (and not starting with HTML)
  /// use `source.php` directly.
  static String? _colorizeScopeFor(String languageId, String code) =>
      languageId == 'php' &&
          !_phpOpenTag.hasMatch(code) &&
          !_shortPhpOpenTag.hasMatch(code) &&
          !_htmlStart.hasMatch(code)
      ? 'source.php'
      : null;

  /// [code] in the language named [language] (an id or alias,
  /// `getLanguageIdByLanguageName`), styled a line at a time, as
  /// `tokenizeToString` colors code blocks in hovers; null when neither
  /// TextMate nor Monarch has a grammar by that name.
  ///
  /// When TextMate is unavailable or has no grammar for the language
  /// (Kotlin and the other Monarch-only ones), Monarch colors it with the
  /// built-in theme of the workbench theme's type.
  ///
  /// When [snippet] is true (standalone fenced code blocks, not file path
  /// excerpts), bare PHP code without a PHP open tag is highlighted with
  /// `source.php` instead of `text.html.php`.
  Future<List<List<TextSpan>>?> colorize(
    String language,
    String code, {
    bool snippet = false,
  }) async {
    if (_disposed) return null;
    final runtime = await _ready();
    if (_disposed) return null;
    final languageId = runtime?.resources.registry.getLanguageIdByLanguageName(
      language,
    );
    if (runtime == null ||
        languageId == null ||
        !runtime.resources.grammarLanguages.contains(languageId)) {
      // No TextMate grammar for it: Monarch, as the editor highlights
      // these, by the id it knows the language by (a VS Code alias maps
      // through the registry, `kt`/`kts` map to Monarch's `kotlin`).
      return _colorizeMonarch(
        monarchLanguageIdFor(languageId ?? language),
        code,
      );
    }
    final document = DocumentSnapshot(code);
    final lines = [
      for (var i = 0; i < document.lineCount; i++)
        code.substring(document.lineStarts[i], document.contentEnds[i]),
    ];
    final tokens = await _tokenizeFromStart(
      runtime,
      languageId,
      lines,
      scopeName: snippet ? _colorizeScopeFor(languageId, code) : null,
    );
    if (tokens == null) return null;
    final theme = runtime.theme;
    return [
      for (final (i, line) in lines.indexed) theme.spans(line, tokens[i]),
    ];
  }

  /// The end-offset tokens of [lines] tokenized from the initial state, as
  /// [colorize] has them.
  @visibleForTesting
  Future<List<Uint32List>?> tokenizeFromStart(
    String languageId,
    List<String> lines, {
    String? scopeName,
  }) async {
    final runtime = await _ready();
    return runtime == null
        ? null
        : _tokenizeFromStart(runtime, languageId, lines, scopeName: scopeName);
  }

  Future<List<Uint32List>?> _tokenizeFromStart(
    _Runtime runtime,
    String languageId,
    List<String> lines, {
    String? scopeName,
  }) {
    final requestId = runtime._nextColorize++;
    final result = runtime.colorizing[requestId] = Completer();
    runtime.channel.send(
      TextMateColorize(
        requestId,
        languageId,
        runtime.resources.registry.languageIdCodec.encodeLanguageId(languageId),
        runtime.resources.maxTokenizationLineLengthOf(languageId),
        lines,
        scopeName: scopeName,
      ),
    );
    return result.future;
  }

  void dispose() {
    _disposed = true;
    _themes.removeListener(_colorThemeChanged);
    _release();
    _editorTheme.dispose();
  }
}

/// A change the worker has not answered yet: lines
/// `[startLineNumber, endLineNumberExclusive)` became [newLineCount] lines
/// at [versionId]. [preservedLanguageId] keeps the pre-edit language at
/// [startLineNumber] in case `acceptEdit` clears tokens to empty/null before
/// the worker replies.
typedef _PendingChange = ({
  int versionId,
  int startLineNumber,
  int endLineNumberExclusive,
  int newLineCount,
  String? preservedLanguageId,
});

/// One document highlighted by the worker; notifies when its spans change.
class TextMateDocument extends ChangeNotifier {
  TextMateDocument._(
    this._owner,
    this._runtime,
    this._id,
    this.languageId,
    DocumentSnapshot snapshot,
  ) : _snapshot = snapshot,
      _tokens = ContiguousTokensStore(
        _runtime.resources.registry.languageIdCodec,
      ),
      _spans = List.filled(snapshot.lineCount, null, growable: true) {
    _open();
  }

  final TextMateSyntax _owner;
  final _Runtime _runtime;
  int _id;

  /// The VS Code language.
  final String languageId;
  DocumentSnapshot _snapshot;
  int _versionId = 1;
  final ContiguousTokensStore _tokens;

  /// Spans by line index, built on first use.
  final List<List<TextSpan>?> _spans;

  /// Lines whose current tokens came from heuristic viewport tokenization
  /// rather than the exact background pass; null until heuristic tokens arrive.
  List<bool>? _heuristic;
  final ListQueue<_PendingChange> _pendingChanges = ListQueue();
  Map<int, List<TextSpan>>? _styledLines;
  (int, int)? _viewport;
  Timer? _viewportTimer;
  Completer<void>? _tokenized;
  bool _noGrammar = false;
  bool _disposed = false;

  DocumentSnapshot get snapshot => _snapshot;

  TextMateEditorTheme get theme => _runtime.theme;

  /// Whether every line of the current [snapshot] has exact (non-heuristic)
  /// tokens from the worker (or this document is disposed or has no loadable
  /// grammar).
  bool get isTokenized {
    if (_disposed || _noGrammar) return true;
    if (_pendingChanges.isNotEmpty) return false;
    final heuristic = _heuristic;
    for (var i = 0; i < _snapshot.lineCount; i++) {
      if (!_tokens.hasLineTokens(i)) return false;
      if (heuristic != null && heuristic[i]) return false;
    }
    return true;
  }

  /// Completes once every line of the current [snapshot] has been tokenized
  /// (or when this document is disposed or its grammar cannot be loaded).
  Future<void> waitUntilTokenized() {
    if (isTokenized) return SynchronousFuture<void>(null);
    return (_tokenized ??= Completer<void>()).future;
  }

  void _completeTokenizedIfReady() {
    if (_tokenized == null && _heuristic == null) return;
    if (!isTokenized) return;
    _heuristic = null;
    final waiting = _tokenized;
    if (waiting == null) return;
    _tokenized = null;
    if (!waiting.isCompleted) waiting.complete();
  }

  void _acceptNoGrammar(int versionId) {
    if (_disposed) return;
    _noGrammar = true;
    _pendingChanges.clear();
    _completeTokenizedIfReady();
  }

  /// The spans of the lines with tokens, by one-based line number, built as
  /// they are read; a new map whenever they change.
  Map<int, List<TextSpan>> get styledLines =>
      _kept ?? (_styledLines ??= _TextMateStyledLines(this));

  /// After a theme change, the spans the lines on screen had, until the
  /// worker's first tokens in the new theme.
  Map<int, List<TextSpan>>? _kept;

  /// The theme changed: tokenized again from the start, as upstream resets
  /// every model's tokenization. Deviation: upstream tokenizes the viewport
  /// on the spot; here the lines on screen keep their old spans until the
  /// worker has tokenized them.
  void _retheme() {
    if (_disposed) return;
    final viewport = _viewport;
    final kept = <int, List<TextSpan>>{};
    if (viewport != null) {
      for (var line = viewport.$1; line <= viewport.$2; line++) {
        if (_spansOf(line - 1) case final spans?) kept[line] = spans;
      }
    }
    _reopen();
    _kept = kept.isEmpty ? null : kept;
    notifyListeners();
  }

  void _open() {
    _noGrammar = false;
    _runtime.documents[_id] = this;
    _runtime.channel.send(
      TextMateOpen(
        _id,
        languageId,
        _runtime.resources.registry.languageIdCodec.encodeLanguageId(
          languageId,
        ),
        _runtime.resources.maxTokenizationLineLengthOf(languageId),
        _versionId,
        [for (var i = 0; i < _snapshot.lineCount; i++) _lineContent(i)],
      ),
    );
  }

  String _lineContent(int index) => _snapshot.text.substring(
    _snapshot.lineStarts[index],
    _snapshot.contentEnds[index],
  );

  /// The text changed to [next]: tokens follow the edit at once
  /// (`ContiguousTokensStore.acceptEdit`), and the worker retokenizes the
  /// lines it touched.
  void update(DocumentSnapshot next) {
    final old = _snapshot;
    if (_disposed || identical(old, next)) return;
    if (old.text == next.text) {
      _snapshot = next;
      return;
    }
    _kept = null;
    // The edit as one replacement, as a model content change describes it.
    final a = old.text;
    final b = next.text;
    var (prefix, suffix) = DocumentSnapshot.sharedEnds(old, next);
    // Never between the CR and LF of a line break.
    if (prefix > 0 && a.codeUnitAt(prefix - 1) == 0x0D) prefix--;
    if (suffix > 0 && a.codeUnitAt(a.length - suffix) == 0x0A) suffix--;
    final start = old.positionAtOffset(prefix);
    final end = old.positionAtOffset(a.length - suffix);
    final (eolCount, firstLineLength, _, _) = countEOL(
      b.substring(prefix, b.length - suffix),
    );
    final preservedLanguageId = languageIdAt(start.lineNumber, 1);
    _snapshot = next;
    _versionId++;
    final removedLines = end.lineNumber - start.lineNumber;
    if (old.lineCount - removedLines + eolCount != next.lineCount) {
      // Not expected: start over rather than misplace tokens.
      _reopen();
      return;
    }

    _tokens.acceptEdit(
      (
        startLineNumber: start.lineNumber,
        startColumn: start.column,
        endLineNumber: end.lineNumber,
        endColumn: end.column,
      ),
      eolCount,
      firstLineLength,
    );
    _spans.replaceRange(
      start.lineNumber - 1,
      end.lineNumber,
      List.filled(eolCount + 1, null),
    );
    _heuristic?.replaceRange(
      start.lineNumber - 1,
      end.lineNumber,
      List.filled(eolCount + 1, false),
    );
    _pendingChanges.add((
      versionId: _versionId,
      startLineNumber: start.lineNumber,
      endLineNumberExclusive: end.lineNumber + 1,
      newLineCount: eolCount + 1,
      preservedLanguageId: preservedLanguageId,
    ));
    _runtime.channel.send(
      TextMateChange(_id, _versionId, start.lineNumber, end.lineNumber + 1, [
        for (var i = 0; i <= eolCount; i++)
          _lineContent(start.lineNumber - 1 + i),
      ]),
    );
    _styledLines = null;
  }

  /// Tokenizes the whole document again, as a new one to the worker (whose
  /// answers about the old one are ignored).
  void _reopen() {
    _runtime.documents.remove(_id);
    _runtime.channel.send(TextMateClose(_id));
    _id = _runtime._nextDocument++;
    _tokens.flush();
    _spans
      ..clear()
      ..addAll(List.filled(_snapshot.lineCount, null));
    _heuristic = null;
    _pendingChanges.clear();
    _styledLines = null;
    _open();
    if (_viewport case (final first, final last)?) {
      _runtime.channel.send(TextMateViewport(_id, first, last));
    }
  }

  /// The one-based lines on screen, tokenized first. Sent 50ms after the
  /// last change, as an attached view's visible ranges are
  /// (`AttachedViewHandler`).
  void setViewport(int first, int last) {
    if (_disposed || _viewport == (first, last)) return;
    _viewport = (first, last);
    _viewportTimer?.cancel();
    _viewportTimer = Timer(const Duration(milliseconds: 50), () {
      if (_disposed) return;
      _runtime.channel.send(TextMateViewport(_id, first, last));
    });
  }

  /// No view shows it now, as a detached view's visible ranges go
  /// (`AttachedViews`): a viewport not sent yet is dropped. The next view
  /// sets its own.
  void clearViewport() {
    _viewportTimer?.cancel();
    _viewportTimer = null;
    _viewport = null;
  }

  /// `TextMateWorkerTokenizerController.setTokensAndStates`: tokens of an
  /// older version are moved past the changes made since, and dropped on
  /// lines those changes touched (the worker sends those again).
  void _acceptTokens(TextMateTokens message) {
    if (_disposed) return;
    while (_pendingChanges.isNotEmpty &&
        _pendingChanges.first.versionId <= message.versionId) {
      _pendingChanges.removeFirst();
    }
    var changed = false;
    for (final (lineNumber, tokens) in message.lines) {
      int? line = lineNumber;
      for (final change in _pendingChanges) {
        if (line! < change.startLineNumber) continue;
        if (line < change.endLineNumberExclusive) {
          line = null;
          break;
        }
        line +=
            change.newLineCount -
            (change.endLineNumberExclusive - change.startLineNumber);
      }
      if (line == null || line > _snapshot.lineCount) continue;
      final index = line - 1;
      final length = _snapshot.contentEnds[index] - _snapshot.lineStarts[index];
      if (message.heuristic) {
        (_heuristic ??= List.filled(
          _snapshot.lineCount,
          false,
          growable: true,
        ))[index] = true;
      } else {
        _heuristic?[index] = false;
      }
      if (_tokens.setTokens(languageId, index, length, tokens, true)) {
        _spans[index] = null;
        changed = true;
      }
    }
    if (changed) {
      _styledLines = null;
      _kept = null;
      notifyListeners();
    }
    if (!message.heuristic && _pendingChanges.isEmpty) {
      _completeTokenizedIfReady();
    }
  }

  List<TextSpan>? _spansOf(int index) {
    if (index < 0 || index >= _snapshot.lineCount) return null;
    if (!_tokens.hasLineTokens(index)) return null;
    final cached = _spans[index];
    if (cached != null) return cached;
    final text = _lineContent(index);
    return _spans[index] = theme.spans(
      text,
      _tokens.getTokens(languageId, index, text),
    );
  }

  /// The end-offset tokens of one-based [lineNumber], null before any came.
  Uint32List? lineTokens(int lineNumber) {
    final index = lineNumber - 1;
    if (index < 0 || index >= _snapshot.lineCount) return null;
    if (!_tokens.hasLineTokens(index)) return null;
    return _tokens.getTokens(languageId, index, _lineContent(index));
  }

  /// The VS Code language id at one-based [lineNumber] and [column] from the
  /// tokenized line, or null before that line has tokens.
  String? languageIdAt(int lineNumber, int column) {
    if (_disposed) return null;
    final index = lineNumber - 1;
    if (index < 0 || index >= _snapshot.lineCount) return null;
    if (_tokens.hasStoredTokens(index)) {
      return _decodeTokenLanguage(index, column);
    }
    // An edit from column 1 or across multiple lines temporarily clears the
    // affected lines' tokens to empty/null until the worker replies; keep the
    // pre-edit embedded language during that pending window.
    for (final change in _pendingChanges.toList().reversed) {
      if (lineNumber >= change.startLineNumber &&
          lineNumber < change.startLineNumber + change.newLineCount) {
        if (change.preservedLanguageId case final preserved?) return preserved;
      }
    }
    if (!_tokens.hasLineTokens(index)) return null;
    return _decodeTokenLanguage(index, column);
  }

  String _decodeTokenLanguage(int index, int column) {
    final text = _lineContent(index);
    final tokens = _tokens.getTokens(languageId, index, text);
    if (tokens.length < 2) return languageId;
    final offset = (column - 1).clamp(0, text.length);
    final tokenIndex = LineTokens.findIndexInTokensArray(tokens, offset);
    final encoded = TokenMetadata.getLanguageId(tokens[tokenIndex * 2 + 1]);
    if (encoded == LanguageId.nullId) return languageId;
    return _runtime.resources.registry.languageIdCodec.decodeLanguageId(
      encoded,
    );
  }

  /// The comment tokens of the language at one-based [lineNumber] and
  /// [column], or null when the line is not tokenized yet or that language has
  /// no bundled comment configuration.
  CommentsConfiguration? commentsAt(int lineNumber, int column) {
    final lang = languageIdAt(lineNumber, column);
    if (lang == null) return null;
    return _runtime.resources.languages.cachedComments(lang);
  }

  Iterable<int> get _linesWithTokens sync* {
    for (var i = 0; i < _snapshot.lineCount; i++) {
      if (_tokens.hasLineTokens(i)) yield i + 1;
    }
  }

  /// The worker is gone.
  void _detach() {
    _disposed = true;
    _viewportTimer?.cancel();
    _completeTokenizedIfReady();
  }

  /// Closed in the worker, which others still use.
  void _close() {
    if (_disposed) return;
    _detach();
    _runtime.documents.remove(_id);
    _runtime.channel.send(TextMateClose(_id));
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }
}

class _TextMateStyledLines extends MapBase<int, List<TextSpan>> {
  _TextMateStyledLines(this._document);

  final TextMateDocument _document;

  @override
  List<TextSpan>? operator [](Object? key) =>
      key is int ? _document._spansOf(key - 1) : null;

  @override
  Iterable<int> get keys => _document._linesWithTokens;

  @override
  void operator []=(int key, List<TextSpan> value) =>
      throw UnsupportedError('Styled lines are read-only');

  @override
  void clear() => throw UnsupportedError('Styled lines are read-only');

  @override
  List<TextSpan>? remove(Object? key) =>
      throw UnsupportedError('Styled lines are read-only');
}
