import 'package:flutter/foundation.dart'
    show ChangeNotifier, Listenable, mapEquals;

import '../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import 'model_provider.dart'
    show ModelProvider, ProviderModel, modelRef, parseModelRef;

/// User-defined display names (`models.displayNames` in `settings.json`) for
/// all models — built-in, third-party provider, and agent plugin models
/// (Antigravity/Codex/ACP).
///
/// Stored independently from `ProviderModel.label`, which upstream sync may
/// populate and overwrite with the upstream's own `display_name`.
///
/// Keys may be a full model reference (`@or/anthropic/claude-opus-4-6`,
/// `@plugin:antigravity/gemini-4-neon`), raw model id (`gemini-4-neon`), or
/// original display label (`Claude Opus 5.5`).
abstract final class ModelDisplayNamesSetting {
  static const settingKey = 'models.displayNames';

  static Map<String, String> parse(Object? value) {
    if (value is! Map) return const {};
    final parsed = <String, String>{};
    for (final MapEntry(:key, :value) in value.entries) {
      if (key is! String || value is! String) continue;
      final k = key.trim();
      final v = value.trim();
      if (k.isEmpty || v.isEmpty) continue;
      parsed[k] = v;
    }
    return Map.unmodifiable(parsed);
  }

  static Map<String, String> Function() current = () => const {};
  static Listenable? changes;
  static void Function(Map<String, String> displayNames)? write;

  static Listenable? _watchedSource;
  static Object? Function()? _watchedRead;
  static Map<String, String> _watchedValue = const {};
  static final _FilteredNotifier _watchedChanges = _FilteredNotifier();

  /// Follows [source] and notifies [changes] only when the parsed
  /// `models.displayNames` map changes by value, so unrelated `settings.json`
  /// edits do not trigger cache rebuilds or UI refreshes.
  static void watch(Listenable source, Object? Function() read) {
    _watchedSource?.removeListener(_onWatchedSourceChanged);
    _watchedSource = source;
    _watchedRead = read;
    _watchedValue = parse(read());
    current = () => _watchedValue;
    changes = _watchedChanges;
    source.addListener(_onWatchedSourceChanged);
  }

  /// Detaches the listener registered by [watch], if any.
  static void stopWatching() {
    _watchedSource?.removeListener(_onWatchedSourceChanged);
    _watchedSource = null;
    _watchedRead = null;
    _watchedValue = const {};
  }

  static void _onWatchedSourceChanged() {
    final read = _watchedRead;
    if (read == null) return;
    final next = parse(read());
    if (mapEquals(next, _watchedValue)) return;
    _watchedValue = next;
    _watchedChanges.notify();
  }
}

class _FilteredNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Resolves the unified display name for a model identified by [id] and raw
/// [label].
///
/// Checks user overrides ([overrides], defaulting to
/// [ModelDisplayNamesSetting.current]) first and falls back to
/// [formatModelDisplayName] when no manual display name is configured.
String resolveModelDisplayName(
  String id,
  String label, {
  Map<String, String>? overrides,
}) {
  final map = overrides ?? ModelDisplayNamesSetting.current();
  if (map.isNotEmpty) {
    final key = matchedDisplayNameKey(map, id, label);
    if (key != null) return map[key]!.trim();
  }
  return formatModelDisplayName(label, id: id);
}

/// Resolves display names for a group of models and appends disambiguating
/// id tags (matching `ModelProvider.labelOf`'s convention) whenever two or
/// more entries end up with the same label.
Map<String, String> resolveModelOptionLabels(
  Iterable<({String id, String rawId, String label})> entries, {
  Map<String, String>? overrides,
}) {
  final map = overrides ?? ModelDisplayNamesSetting.current();
  final resolved = [
    for (final entry in entries)
      (
        id: entry.id,
        rawId: entry.rawId,
        label: resolveModelDisplayName(entry.id, entry.label, overrides: map),
      ),
  ];
  return disambiguateModelLabels(resolved);
}

/// Appends the distinguishing prefix or id to any entries sharing the same
/// display label (e.g. `GPT-6.1 Terra (congee)` and
/// `GPT-6.1 Terra (github-copilot)`).
Map<String, String> disambiguateModelLabels(
  List<({String id, String rawId, String label})> entries,
) {
  final byLabel = <String, List<({String id, String rawId, String label})>>{};
  for (final entry in entries) {
    (byLabel[entry.label] ??= []).add(entry);
  }
  final out = <String, String>{};
  for (final MapEntry(key: label, value: group) in byLabel.entries) {
    if (group.length == 1) {
      out[group.single.id] = label;
      continue;
    }
    for (final (entry, tag) in _disambiguatingTags(group)) {
      out[entry.id] = '$label ($tag)';
    }
  }
  return out;
}

Iterable<(({String id, String rawId, String label}), String)>
_disambiguatingTags(
  List<({String id, String rawId, String label})> same,
) sync* {
  final parts = [for (final entry in same) entry.rawId.split('/')];
  var shared = 0;
  while (parts.every((p) => p.length > shared + 1) &&
      parts.every(
        (p) =>
            p[p.length - 1 - shared] ==
            parts.first[parts.first.length - 1 - shared],
      )) {
    shared++;
  }
  for (final (i, entry) in same.indexed) {
    final p = parts[i];
    yield (
      entry,
      shared == 0 ? entry.rawId : p.sublist(0, p.length - shared).join('/'),
    );
  }
}

/// Resolves unified display names for all enabled chat models of [provider],
/// disambiguating any models whose resolved labels collide.
Map<String, String> resolveProviderModelLabels(
  ModelProvider provider, {
  Map<String, String>? overrides,
}) => resolveModelOptionLabels([
  for (final model in provider.enabledModels)
    (
      id: modelRef(provider.id, model.id),
      rawId: model.id,
      label: model.displayName,
    ),
], overrides: overrides);

/// Resolves the unified display name for a single [model] belonging to
/// [provider], taking sibling collisions among [ModelProvider.enabledModels]
/// into account.
String resolvedProviderModelLabel(
  ModelProvider provider,
  ProviderModel model, {
  Map<String, String>? overrides,
}) {
  final ref = modelRef(provider.id, model.id);
  final labels = resolveProviderModelLabels(provider, overrides: overrides);
  return labels[ref] ??
      resolveModelDisplayName(
        ref,
        provider.labelOf(model),
        overrides: overrides,
      );
}

/// Returns the key in [map] matching [id] or [label] under the same precedence
/// rules as [resolveModelDisplayName], or null when none matches.
String? matchedDisplayNameKey(
  Map<String, String> map,
  String id,
  String label,
) {
  if (map.isEmpty) return null;
  final candidates = _overrideCandidates(id, label);
  for (final key in candidates) {
    final hit = map[key]?.trim();
    if (hit != null && hit.isNotEmpty) return key;
  }
  final lowerKeyMap = <String, String>{
    for (final MapEntry(:key, :value) in map.entries)
      if (value.trim().isNotEmpty) key.toLowerCase(): key,
  };
  for (final key in candidates) {
    final hitKey = lowerKeyMap[key.toLowerCase()];
    if (hitKey != null) return hitKey;
  }
  return null;
}

List<String> _overrideCandidates(String id, String label) {
  final seen = <String>{};
  final out = <String>[];
  void add(String? value) {
    final trimmed = value?.trim();
    if (trimmed != null && trimmed.isNotEmpty && seen.add(trimmed)) {
      out.add(trimmed);
    }
  }

  add(id);
  if (id.startsWith('@')) add(id.substring(1));
  if (parsePluginModelRef(id) case final ref?) {
    add(ref.modelId);
    final slash = ref.modelId.lastIndexOf('/');
    if (slash >= 0) add(ref.modelId.substring(slash + 1));
  } else if (parseModelRef(id) case final ref?) {
    add(ref.model);
    final slash = ref.model.lastIndexOf('/');
    if (slash >= 0) add(ref.model.substring(slash + 1));
  } else {
    final slash = id.lastIndexOf('/');
    if (slash >= 0) add(id.substring(slash + 1));
  }
  add(label);
  return out;
}

/// Known canonical model-maker prefixes that can be stripped when they are the
/// sole slash segment (e.g. `openai/gpt-5.4-codex`). Multi-segment routing or
/// billing prefixes like `Pro/deepseek-ai/...` and non-maker route prefixes
/// like `congee/...` or `github-copilot/...` are preserved.
const _knownVendorSlugs = {
  'anthropic',
  'openai',
  'google',
  'deepseek',
  'deepseek-ai',
  'qwen',
  'moonshotai',
  'zai',
  'zhipu',
  'zhipuai',
  'minimax',
  'meta',
  'meta-llama',
  'mistral',
  'mistralai',
  'cohere',
  'x-ai',
  'xai',
  'ai21',
};

final _vendorColonPrefix = RegExp(r'^[A-Za-z][A-Za-z0-9.\- ]{1,20}:\s+(.+)$');
final _bedrockPrefix = RegExp(
  r'^(?:(?:us|eu|ap|global)\.)?(?:anthropic|amazon|meta|mistral|cohere|deepseek|ai21|google|openai)\.',
  caseSensitive: false,
);
final _noisyParens = RegExp(
  r'\s*\((?:recommended|preview|'
  r'20\d{2}[-/.]?\d{2}[-/.]?\d{2}|'
  r'(?:0[1-9]|1[0-2])[-/.](?:0[1-9]|[12]\d|3[01]))\)\s*$',
  caseSensitive: false,
);
final _trailingBedrockOrDateTag = RegExp(
  r'(?:-v\d+:\d+|@\d{6,8})$',
  caseSensitive: false,
);
final _trailingDateOrQualifier = RegExp(
  r'(?:[-_\s]+(?:20\d{2}[-_.]?\d{2}[-_.]?\d{2}|'
  r'(?:0[1-9]|1[0-2])[-_](?:0[1-9]|[12]\d|3[01])|'
  r'preview|experimental|exp|latest))$',
  caseSensitive: false,
);
final _trailingCompactMmdd = RegExp(
  r'^(.*[-_\s][A-Za-z0-9.]+)[-_](?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])$',
);
final _claudeVariantFirst = RegExp(
  r'^claude[\s_-]+(opus|sonnet|haiku)(?:[\s_-]+(\d+(?:[.-]\d+)?))?(.*)$',
  caseSensitive: false,
);
final _claudeVersionFirst = RegExp(
  r'^claude[\s_-]+(\d+(?:[.-]\d+)?)[\s_-]+(opus|sonnet|haiku)(.*)$',
  caseSensitive: false,
);
final _geminiCodename = RegExp(
  r'^gemini[\s_-]+(neon|carbon|helium|hydrogen)(.*)$',
  caseSensitive: false,
);
final _geminiVersionedCodenameSlug = RegExp(
  r'^gemini-\d+(?:\.\d+)?-(neon|carbon|helium|hydrogen)(.*)$',
  caseSensitive: false,
);
final _gptSlug = RegExp(r'^gpt-(.+)$', caseSensitive: false);
final _geminiSlug = RegExp(r'^gemini-(.+)$', caseSensitive: false);
final _deepseekSlug = RegExp(r'^deepseek-(.+)$', caseSensitive: false);
final _kimiSlug = RegExp(r'^kimi-(.+)$', caseSensitive: false);
final _glmSlug = RegExp(r'^glm-(.+)$', caseSensitive: false);
final _minimaxSlug = RegExp(r'^minimax-(.+)$', caseSensitive: false);
final _grokSlug = RegExp(r'^grok-(.+)$', caseSensitive: false);
final _qwenSlug = RegExp(r'^qwen(\d*(?:\.\d+)?)-(.+)$', caseSensitive: false);
final _whitespace = RegExp(r'\s+');

/// Automatic compact display name for models without a manually edited label.
///
/// Strips known vendor-colon and single-segment model-maker prefixes, Bedrock
/// region prefixes, snapshot dates, and pure release-channel qualifiers
/// (`recommended`, `preview`, `experimental`, `latest`) while preserving
/// billing/capability suffixes (`:free`, `:online`, `(1M context)`,
/// quantization tags like `FP8`/`BF16`, `Instruct`), meaningful tags like
/// `(Neon)` or `(thinking)`, and disambiguating route prefixes (such as
/// `Pro/...`, `congee/...`, `github-copilot/...`).
String formatModelDisplayName(String label, {String? id}) {
  var text = label.trim();
  if (text.isEmpty) text = id?.trim() ?? '';
  if (text.isEmpty) return '';

  // 1. Strip leading vendor-colon labels ("Anthropic: ..."), single-segment
  //    canonical maker prefixes ("openai/..."), and Bedrock region prefixes
  //    ("us.anthropic...."). Multi-segment or route prefixes ("Pro/...",
  //    "congee/...") are kept intact.
  if (_vendorColonPrefix.firstMatch(text) case final match?) {
    final rest = match.group(1)!.trim();
    if (rest.isNotEmpty) text = rest;
  }
  text = _stripSingleKnownVendorPrefix(text);
  final withoutBedrock = text.replaceFirst(_bedrockPrefix, '').trim();
  if (withoutBedrock.isNotEmpty) text = withoutBedrock;

  // 2. Strip snapshot dates and pure noise qualifiers while keeping billing,
  //    capability, context-window, and quantization markers.
  var changed = true;
  while (changed) {
    changed = false;
    final nextParens = text.replaceFirst(_noisyParens, '').trim();
    if (nextParens.isNotEmpty && nextParens != text) {
      text = nextParens;
      changed = true;
    }
    final nextTag = text.replaceFirst(_trailingBedrockOrDateTag, '').trim();
    if (nextTag.isNotEmpty && nextTag != text) {
      text = nextTag;
      changed = true;
    }
    final nextQual = text.replaceFirst(_trailingDateOrQualifier, '').trim();
    if (nextQual.isNotEmpty && nextQual != text) {
      text = nextQual;
      changed = true;
    }
    if (_trailingCompactMmdd.firstMatch(text) case final match?) {
      final candidate = match.group(1)!.trim();
      if (candidate.isNotEmpty && candidate != text) {
        text = candidate;
        changed = true;
      }
    }
  }

  // 3. Claude & Gemini codename families: drop the redundant brand prefix when
  //    the codename itself identifies the model (brand icon sits beside it).
  if (_formatClaude(text) case final claude?) {
    return claude;
  }
  if (_formatGeminiCodename(text) case final gemini?) {
    return gemini;
  }

  // 4. Raw kebab-case slugs (no spaces, no remaining route slash): format
  //    well-known families compactly without mangling human-formatted names,
  //    routed names, or short ids like o3-pro.
  if (!text.contains(' ') && !text.contains('/') && text.contains('-')) {
    if (_formatKnownSlug(text) case final formatted?) {
      return formatted;
    }
  }

  return text.replaceAll(_whitespace, ' ').trim();
}

String _stripSingleKnownVendorPrefix(String text) {
  final firstSlash = text.indexOf('/');
  if (firstSlash <= 0) return text;
  // Multi-segment names such as "Pro/deepseek-ai/DeepSeek-V3.2:free" or
  // "openrouter/openai/gpt-4o" carry billing or routing context.
  if (text.indexOf('/', firstSlash + 1) >= 0) return text;
  final prefix = text.substring(0, firstSlash).trim().toLowerCase();
  if (!_knownVendorSlugs.contains(prefix)) return text;
  final rest = text.substring(firstSlash + 1).trim();
  return rest.isNotEmpty ? rest : text;
}

String? _formatClaude(String text) {
  if (_claudeVariantFirst.firstMatch(text) case final match?) {
    final variant = _titleWord(match.group(1)!);
    final version = match.group(2)?.replaceAll('-', '.');
    final base = [variant, ?version].join(' ');
    return _appendTail(base, match.group(3) ?? '');
  }
  if (_claudeVersionFirst.firstMatch(text) case final match?) {
    final version = match.group(1)!.replaceAll('-', '.');
    final variant = _titleWord(match.group(2)!);
    final base = '$variant $version';
    return _appendTail(base, match.group(3) ?? '');
  }
  return null;
}

String? _formatGeminiCodename(String text) {
  final match =
      _geminiCodename.firstMatch(text) ??
      _geminiVersionedCodenameSlug.firstMatch(text);
  if (match == null) return null;
  final codename = _titleWord(match.group(1)!);
  return _appendTail(codename, match.group(2) ?? '');
}

String _appendTail(String base, String rawTail) {
  var cleaned = rawTail.trim();
  if (cleaned.isEmpty) return base;
  if (cleaned.startsWith(':')) return '$base$cleaned';
  if (cleaned.startsWith('-') || cleaned.startsWith('_')) {
    cleaned = cleaned.substring(1).replaceAll(RegExp(r'[-_]+'), ' ').trim();
  }
  cleaned = cleaned.replaceAll(_whitespace, ' ');
  return cleaned.isEmpty ? base : '$base $cleaned';
}

String? _formatKnownSlug(String slug) {
  if (_gptSlug.firstMatch(slug) case final match?) {
    if (slug.startsWith('GPT-')) return slug;
    final parts = match
        .group(1)!
        .split('-')
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return null;
    final head = 'GPT-${parts.first}';
    if (parts.length == 1) return head;
    final rest = [for (final p in parts.skip(1)) _slugWord(p)];
    return '$head ${rest.join(' ')}';
  }
  if (_geminiSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'Gemini ${parts.map(_slugWord).join(' ')}';
  }
  if (_deepseekSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'DeepSeek ${parts.map(_slugWord).join(' ')}';
  }
  if (_kimiSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'Kimi ${parts.map(_slugWord).join(' ')}';
  }
  if (_glmSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'GLM ${parts.map(_slugWord).join(' ')}';
  }
  if (_minimaxSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'MiniMax ${parts.map(_slugWord).join(' ')}';
  }
  if (_grokSlug.firstMatch(slug) case final match?) {
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty);
    return 'Grok ${parts.map(_slugWord).join(' ')}';
  }
  if (_qwenSlug.firstMatch(slug) case final match?) {
    final ver = match.group(1)!;
    final parts = match.group(2)!.split('-').where((p) => p.isNotEmpty);
    final head = ver.isEmpty ? 'Qwen' : 'Qwen$ver';
    return '$head ${parts.map(_slugWord).join(' ')}';
  }
  return null;
}

String _slugWord(String token) {
  final lower = token.toLowerCase();
  return switch (lower) {
    'mini' || 'nano' || 'micro' => lower,
    'pro' ||
    'flash' ||
    'lite' ||
    'ultra' ||
    'codex' ||
    'coder' ||
    'chat' ||
    'turbo' ||
    'plus' ||
    'max' ||
    'fast' ||
    'code' ||
    'reasoner' ||
    'thinking' ||
    'instruct' ||
    'neon' ||
    'carbon' ||
    'helium' ||
    'hydrogen' => _titleWord(lower),
    _ when RegExp(r'^[rvkm]\d+(?:\.\d+)?$').hasMatch(lower) =>
      lower.toUpperCase(),
    _ when RegExp(r'^\d+(?:\.\d+)?[bm]$').hasMatch(lower) =>
      lower.toUpperCase(),
    _ => token,
  };
}

String _titleWord(String word) => word.isEmpty
    ? word
    : word[0].toUpperCase() + word.substring(1).toLowerCase();
