import '../kernel/kernel_types.dart' show KernelOption, RateLimitWindow;
import '../kernel/plugins/plugin_model_ref.dart'
    show parsePluginModelRef, pluginDefaultModelId;
import '../kernel/plugins/plugin_status.dart'
    show PluginQuotaBucket, PluginQuotaGroup, PluginQuotaSnapshot;
import 'antigravity/antigravity_api.dart'
    show antigravityPoolName, splitAntigravityId;
import 'codex/codex_usage.dart';
import 'model_provider.dart' show ProviderModel;

/// Whether [quota] is null or contains no quota buckets in any group.
bool isPluginQuotaEmpty(PluginQuotaSnapshot? quota) =>
    quota == null || quota.groups.every((group) => group.buckets.isEmpty);

/// Masks an email address (e.g. `alice@example.com` → `al***ce@example.com`)
/// while leaving non-email identifiers and already-masked values unchanged.
String maskPluginAccount(String account) {
  final trimmed = account.trim();
  final at = trimmed.indexOf('@');
  if (at <= 0 || at >= trimmed.length - 1) return trimmed;
  final local = trimmed.substring(0, at);
  if (local.contains('***')) return trimmed;
  final domain = trimmed.substring(at);
  final masked = switch (local.length) {
    <= 3 => '${local[0]}***',
    4 => '${local[0]}***${local[3]}',
    _ => '${local.substring(0, 2)}***${local.substring(local.length - 2)}',
  };
  return '$masked$domain';
}

/// Converts a [PluginQuotaSnapshot] into a flat list of [CodexWindow]s,
/// preserving group and bucket order.
List<CodexWindow> pluginQuotaWindows(
  PluginQuotaSnapshot quota, {
  String locale = 'en',
}) => [
  for (final group in quota.groups)
    for (final bucket in group.buckets) _toWindow(group, bucket, locale),
];

/// Converts a [PluginQuotaSnapshot] into a [CodexUsage] containing every
/// group's windows.
CodexUsage pluginQuotaToCodexUsage(
  PluginQuotaSnapshot quota, {
  String locale = 'en',
  DateTime? now,
}) => CodexUsage(
  at: quota.updatedAtDateTime ?? now ?? DateTime.now(),
  windowList: pluginQuotaWindows(quota, locale: locale),
);

/// Converts a [PluginQuotaSnapshot] into [RateLimitWindow] rows suitable for
/// the context usage panel.
List<RateLimitWindow> pluginQuotaToLimits(
  PluginQuotaSnapshot quota, {
  String locale = 'en',
}) {
  String shortGroup(String name) =>
      name.trim().isEmpty ? '' : antigravityPoolName(name);
  String shortWindow(PluginQuotaBucket bucket) =>
      switch (bucket.window.toLowerCase().trim()) {
        '5h' || 'five_hour' => '5-hour',
        'weekly' || '7d' => 'Weekly',
        'daily' || '24h' || '1d' => 'Daily',
        final other when other.isNotEmpty => other,
        _ => bucket.name.resolve(locale).trim(),
      };
  return [
    for (final group in quota.groups)
      for (final bucket in group.buckets)
        RateLimitWindow(
          [
            shortGroup(group.name.resolve(locale)),
            shortWindow(bucket),
          ].where((part) => part.isNotEmpty).join(' · '),
          bucket.usedFraction,
          resetsAt: bucket.resetDateTime?.toLocal(),
        ),
  ];
}

/// The quota windows in [quota] that apply to [model], or all windows when no
/// model (or a plugin's placeholder `default` model) is selected. A selected
/// model without a matching group has no known quota windows.
///
/// Accepts either a raw model id (`gemini-2.5-pro`) or a plugin model ref
/// (`@plugin:<pluginId>/<modelId>`).
List<CodexWindow> pluginQuotaWindowsFor(
  PluginQuotaSnapshot quota,
  String? model, {
  Iterable<ProviderModel> models = const [],
  Iterable<KernelOption> options = const [],
  String locale = 'en',
}) {
  if (model == null || model.isEmpty) {
    return pluginQuotaWindows(quota, locale: locale);
  }
  final parsed = parsePluginModelRef(model);
  final modelId = parsed?.modelId ?? model;
  if (modelId.isEmpty || modelId == pluginDefaultModelId) {
    return pluginQuotaWindows(quota, locale: locale);
  }
  final matched = _groupsFor(
    quota.groups,
    model,
    modelId,
    models: models,
    options: options,
    locale: locale,
  );
  return [
    for (final group in matched)
      for (final bucket in group.buckets) _toWindow(group, bucket, locale),
  ];
}

/// Latest future reset time among exhausted windows in [windows]; null when
/// none are exhausted at [now].
DateTime? pluginQuotaLimitedUntil(List<CodexWindow> windows, DateTime now) {
  DateTime? latest;
  for (final window in windows) {
    final resets = window.resetsAt;
    if (window.usedPercent < 100 || resets == null || !resets.isAfter(now)) {
      continue;
    }
    if (latest == null || resets.isAfter(latest)) latest = resets;
  }
  return latest;
}

CodexWindow _toWindow(
  PluginQuotaGroup group,
  PluginQuotaBucket bucket,
  String locale,
) {
  final rawGroupName = group.name.resolve(locale).trim();
  final pool = rawGroupName.isEmpty ? '' : antigravityPoolName(rawGroupName);
  final minutes = switch (bucket.window.toLowerCase().trim()) {
    '5h' || 'five_hour' => 300,
    'daily' || '24h' || '1d' => 1440,
    'weekly' || '7d' => 10080,
    _ => null,
  };
  final bucketName = bucket.name.resolve(locale).trim();
  final label = minutes == null
      ? [
          if (pool.isNotEmpty) pool,
          if (bucketName.isNotEmpty) bucketName,
        ].join(' ')
      : (pool.isEmpty ? null : pool);
  return CodexWindow(
    usedPercent: (bucket.usedFraction * 100).clamp(0, 100).toDouble(),
    minutes: minutes,
    resetsAt: bucket.resetDateTime,
    name: label == null || label.isEmpty ? null : label,
  );
}

List<PluginQuotaGroup> _groupsFor(
  List<PluginQuotaGroup> groups,
  String rawModel,
  String modelId, {
  required Iterable<ProviderModel> models,
  required Iterable<KernelOption> options,
  required String locale,
}) {
  final baseId = splitAntigravityId(modelId).$1;
  final providerLabel = models
      .where((m) => m.id == rawModel || m.id == modelId || m.id == baseId)
      .map((m) => m.label)
      .nonNulls
      .firstOrNull;
  final optionLabel =
      providerLabel ??
      options
          .where((o) {
            final optModel = parsePluginModelRef(o.id)?.modelId ?? o.id;
            return o.id == rawModel ||
                o.id == modelId ||
                optModel == modelId ||
                optModel == baseId;
          })
          .map((o) => o.label)
          .where((label) => label.trim().isNotEmpty)
          .firstOrNull;
  final candidates = _candidates(modelId, optionLabel);

  final explicit = [
    for (final group in groups)
      if (_listsModel(group, candidates, locale)) group,
  ];
  if (explicit.isNotEmpty) return explicit;

  final owned = [
    for (final group in groups)
      if (_ownsModel(group, candidates, locale)) group,
  ];
  if (owned.isNotEmpty) return owned;

  final vendor = _vendorOf(modelId);
  return [
    for (final group in groups)
      if (!_isVersioned(group, locale) &&
          _groupSearchText(group, locale).contains(vendor))
        group,
  ];
}

Iterable<String> _variants(String fallback, String localized) sync* {
  if (fallback.isNotEmpty) yield fallback;
  if (localized.isNotEmpty && localized != fallback) yield localized;
}

String _groupSearchText(PluginQuotaGroup group, String locale) {
  final nameFallback = group.name.fallback;
  final nameLocal = group.name.resolve(locale);
  final descFallback = group.description?.fallback ?? '';
  final descLocal = group.description?.resolve(locale) ?? '';
  return [
    ..._variants(nameFallback, nameLocal),
    ..._variants(descFallback, descLocal),
  ].join(' ').toLowerCase();
}

bool _isVersioned(PluginQuotaGroup group, String locale) {
  for (final name in _variants(
    group.name.fallback,
    group.name.resolve(locale),
  )) {
    if (RegExp('[0-9]').hasMatch(antigravityPoolName(name))) return true;
  }
  return false;
}

bool _listsModel(
  PluginQuotaGroup group,
  List<String> candidates,
  String locale,
) {
  final desc = group.description;
  if (desc == null || desc.isEmpty) return false;
  for (final description in _variants(desc.fallback, desc.resolve(locale))) {
    final colon = description.indexOf(':');
    final tail = colon >= 0 ? description.substring(colon + 1) : description;
    for (final raw in tail.split(',')) {
      final listed = raw.trim().toLowerCase();
      if (listed.isEmpty) continue;
      for (final candidate in candidates) {
        if (candidate == listed ||
            candidate.startsWith('$listed ') ||
            candidate.startsWith('$listed(')) {
          return true;
        }
      }
    }
  }
  return false;
}

bool _ownsModel(
  PluginQuotaGroup group,
  List<String> candidates,
  String locale,
) {
  for (final name in _variants(
    group.name.fallback,
    group.name.resolve(locale),
  )) {
    final pool = antigravityPoolName(name);
    if (!RegExp('[0-9]').hasMatch(pool)) continue;
    final lower = pool.toLowerCase();
    for (final candidate in candidates) {
      if (candidate == lower ||
          candidate.startsWith('$lower ') ||
          candidate.startsWith('$lower(')) {
        return true;
      }
    }
  }
  return false;
}

List<String> _candidates(String modelId, String? modelLabel) {
  final baseId = splitAntigravityId(modelId).$1;
  final out = <String>[];
  void add(String? value) {
    final clean = value?.trim().toLowerCase();
    if (clean != null && clean.isNotEmpty && !out.contains(clean)) {
      out.add(clean);
    }
  }

  if (modelLabel != null) {
    add(modelLabel);
    add(modelLabel.replaceFirst(RegExp(r'\s*\([^)]+\)$'), ''));
  }
  add(baseId.replaceAll('-', ' '));
  add(modelId.replaceAll('-', ' '));
  return out;
}

String _vendorOf(String id) {
  final lower = id.toLowerCase();
  if (lower.startsWith('gemini')) return 'gemini';
  if (lower.startsWith('claude')) return 'claude';
  if (lower.startsWith('gpt')) return 'gpt';
  return lower.split('-').first;
}
