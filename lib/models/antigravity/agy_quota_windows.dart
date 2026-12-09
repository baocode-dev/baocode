import '../../kernel/antigravity/agy_runtime.dart'
    show AgyQuota, AgyQuotaBucket, AgyQuotaGroup;
import '../codex/codex_usage.dart';
import '../model_provider.dart' show ProviderModel;
import 'antigravity_api.dart' show antigravityPoolName, splitAntigravityId;

/// Converts an [AgyQuota] snapshot from `agy --print /usage --output-format json`
/// into a [CodexUsage] containing every group's windows.
CodexUsage agyQuotaToCodexUsage(AgyQuota quota) => CodexUsage(
  at: quota.fetchedAt,
  windowList: [
    for (final group in quota.groups)
      for (final bucket in group.buckets) _toWindow(group, bucket),
  ],
);

/// The quota windows in [quota] that apply to [model], or all windows when
/// [model] is null or matches no specific group.
List<CodexWindow> agyQuotaWindowsFor(
  AgyQuota quota,
  String? model, {
  Iterable<ProviderModel> models = const [],
}) {
  if (model == null || model.isEmpty) {
    return agyQuotaToCodexUsage(quota).windows;
  }
  final matched = _groupsFor(quota.groups, model, models: models);
  if (matched.isEmpty) return agyQuotaToCodexUsage(quota).windows;
  return [
    for (final group in matched)
      for (final bucket in group.buckets) _toWindow(group, bucket),
  ];
}

/// Latest future reset time among exhausted windows in [windows]; null when
/// none are exhausted at [now].
DateTime? agyQuotaLimitedUntil(List<CodexWindow> windows, DateTime now) {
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

CodexWindow _toWindow(AgyQuotaGroup group, AgyQuotaBucket bucket) {
  final pool = group.name.trim().isEmpty ? '' : antigravityPoolName(group.name);
  final minutes = switch (bucket.window.toLowerCase().trim()) {
    '5h' || 'five_hour' => 300,
    'daily' || '24h' || '1d' => 1440,
    'weekly' || '7d' => 10080,
    _ => null,
  };
  final label = minutes == null
      ? [
          if (pool.isNotEmpty) pool,
          if (bucket.name.trim().isNotEmpty) bucket.name.trim(),
        ].join(' ')
      : (pool.isEmpty ? null : pool);
  return CodexWindow(
    usedPercent: (bucket.usedFraction * 100).clamp(0, 100).toDouble(),
    minutes: minutes,
    resetsAt: bucket.resetTime,
    name: label == null || label.isEmpty ? null : label,
  );
}

List<AgyQuotaGroup> _groupsFor(
  List<AgyQuotaGroup> groups,
  String model, {
  Iterable<ProviderModel> models = const [],
}) {
  final baseId = splitAntigravityId(model).$1;
  final label = models
      .where((m) => m.id == model || m.id == baseId)
      .map((m) => m.label)
      .nonNulls
      .firstOrNull;
  final candidates = _candidates(model, label);

  final explicit = [
    for (final group in groups)
      if (_listsModel(group, candidates)) group,
  ];
  if (explicit.isNotEmpty) return explicit;

  final owned = [
    for (final group in groups)
      if (_ownsModel(group, candidates)) group,
  ];
  if (owned.isNotEmpty) return owned;

  final vendor = _vendorOf(model);
  return [
    for (final group in groups)
      if (!_isVersioned(group) &&
          '${group.name} ${group.description ?? ''}'.toLowerCase().contains(
            vendor,
          ))
        group,
  ];
}

bool _isVersioned(AgyQuotaGroup group) =>
    RegExp('[0-9]').hasMatch(antigravityPoolName(group.name));

bool _listsModel(AgyQuotaGroup group, List<String> candidates) {
  final description = group.description;
  if (description == null || description.isEmpty) return false;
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
  return false;
}

bool _ownsModel(AgyQuotaGroup group, List<String> candidates) {
  final pool = antigravityPoolName(group.name);
  if (!RegExp('[0-9]').hasMatch(pool)) return false;
  final lower = pool.toLowerCase();
  for (final candidate in candidates) {
    if (candidate == lower ||
        candidate.startsWith('$lower ') ||
        candidate.startsWith('$lower(')) {
      return true;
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
