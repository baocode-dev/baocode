import 'package:flutter/foundation.dart' show Listenable;

import '../kernel/plugins/plugin_model_ref.dart' show parsePluginModelRef;
import 'model_provider.dart' show parseModelRef;

/// User-defined display names (`models.displayNames` in `settings.json`) for
/// models that do not have a `ProviderModel.label` of their own (agent plugin
/// models such as Antigravity/Codex/ACP and built-in models).
///
/// Keys may be a full model reference (`@plugin:antigravity/gemini-4-neon`),
/// raw model id (`gemini-4-neon`), or original display label
/// (`Claude Opus 5.5`).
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

final _vendorColonPrefix = RegExp(
  r'^[A-Za-z][A-Za-z0-9.\- ]{1,20}:\s+(.+)$',
);
final _slashPrefix = RegExp(r'^(?:[A-Za-z0-9._-]+/)+');
final _bedrockPrefix = RegExp(
  r'^(?:(?:us|eu|ap|global)\.)?(?:anthropic|amazon|meta|mistral|cohere|deepseek|ai21|google|openai)\.',
  caseSensitive: false,
);
final _noisyParens = RegExp(
  r'\s*\((?:recommended|preview|experimental|beta|alpha|free|latest|stable|'
  r'\d+(?:\.\d+)?\s*[km]\s*context|'
  r'20\d{2}[-/.]?\d{2}[-/.]?\d{2}|'
  r'(?:0[1-9]|1[0-2])[-/.](?:0[1-9]|[12]\d|3[01]))\)\s*$',
  caseSensitive: false,
);
final _trailingColonOrAtTag = RegExp(
  r'(?:-v\d+:\d+|:(?:free|beta|exacto|nitro|floor|online|extended)|@\d{6,8})$',
  caseSensitive: false,
);
final _trailingDateOrQualifier = RegExp(
  r'(?:[-_\s]+(?:20\d{2}[-_.]?\d{2}[-_.]?\d{2}|'
  r'(?:0[1-9]|1[0-2])[-_](?:0[1-9]|[12]\d|3[01])|'
  r'preview|experimental|exp|latest|instruct|fp8|bf16|it))$',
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
/// Strips vendor/router prefixes, snapshot dates, and noisy qualifiers
/// (keeping meaningful tags like `(Neon)` or `(thinking)`), shortens Claude
/// family names (`Claude Opus 5.5` -> `Opus 5.5`), and tidies raw kebab-case
/// slugs (`gemini-2.5-pro-preview-05-06` -> `Gemini 2.5 Pro`).
String formatModelDisplayName(String label, {String? id}) {
  var text = label.trim();
  if (text.isEmpty) text = id?.trim() ?? '';
  if (text.isEmpty) return '';

  // 1. Strip leading vendor/router prefixes ("Anthropic: ...", "openai/...",
  //    "us.anthropic....").
  if (_vendorColonPrefix.firstMatch(text) case final match?) {
    final rest = match.group(1)!.trim();
    if (rest.isNotEmpty) text = rest;
  }
  final withoutSlash = text.replaceFirst(_slashPrefix, '').trim();
  if (withoutSlash.isNotEmpty) text = withoutSlash;
  final withoutBedrock = text.replaceFirst(_bedrockPrefix, '').trim();
  if (withoutBedrock.isNotEmpty) text = withoutBedrock;

  // 2. Strip noisy trailing parentheticals, tags, dates, and qualifiers.
  var changed = true;
  while (changed) {
    changed = false;
    final nextParens = text.replaceFirst(_noisyParens, '').trim();
    if (nextParens.isNotEmpty && nextParens != text) {
      text = nextParens;
      changed = true;
    }
    final nextTag = text.replaceFirst(_trailingColonOrAtTag, '').trim();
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

  // 4. Raw kebab-case slugs (no spaces): format well-known families compactly
  //    without mangling already human-formatted names or short ids like o3-pro.
  if (!text.contains(' ') && text.contains('-')) {
    if (_formatKnownSlug(text) case final formatted?) {
      return formatted;
    }
  }

  return text.replaceAll(_whitespace, ' ').trim();
}

String? _formatClaude(String text) {
  if (_claudeVariantFirst.firstMatch(text) case final match?) {
    final variant = _titleWord(match.group(1)!);
    final version = match.group(2)?.replaceAll('-', '.');
    final rest = _cleanTail(match.group(3) ?? '');
    return [variant, ?version, if (rest.isNotEmpty) rest].join(' ');
  }
  if (_claudeVersionFirst.firstMatch(text) case final match?) {
    final version = match.group(1)!.replaceAll('-', '.');
    final variant = _titleWord(match.group(2)!);
    final rest = _cleanTail(match.group(3) ?? '');
    return [variant, version, if (rest.isNotEmpty) rest].join(' ');
  }
  return null;
}

String? _formatGeminiCodename(String text) {
  final match =
      _geminiCodename.firstMatch(text) ??
      _geminiVersionedCodenameSlug.firstMatch(text);
  if (match == null) return null;
  final codename = _titleWord(match.group(1)!);
  final rest = _cleanTail(match.group(2) ?? '');
  return rest.isEmpty ? codename : '$codename $rest';
}

String _cleanTail(String tail) {
  var cleaned = tail.trim();
  if (cleaned.isEmpty) return '';
  if (cleaned.startsWith('-') || cleaned.startsWith('_')) {
    cleaned = cleaned.substring(1).replaceAll(RegExp(r'[-_]+'), ' ').trim();
  }
  return cleaned.replaceAll(_whitespace, ' ');
}

String? _formatKnownSlug(String slug) {
  if (_gptSlug.firstMatch(slug) case final match?) {
    if (slug.startsWith('GPT-')) return slug;
    final parts = match.group(1)!.split('-').where((p) => p.isNotEmpty).toList();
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
    'pro' || 'flash' || 'lite' || 'ultra' || 'codex' || 'coder' || 'chat' ||
    'turbo' || 'plus' || 'max' || 'fast' || 'code' || 'reasoner' || 'thinking' ||
    'neon' || 'carbon' || 'helium' || 'hydrogen' => _titleWord(lower),
    _ when RegExp(r'^[rvkm]\d+(?:\.\d+)?$').hasMatch(lower) =>
      lower.toUpperCase(),
    _ when RegExp(r'^\d+(?:\.\d+)?[bm]$').hasMatch(lower) =>
      lower.toUpperCase(),
    _ => token,
  };
}

String _titleWord(String word) =>
    word.isEmpty ? word : word[0].toUpperCase() + word.substring(1).toLowerCase();
