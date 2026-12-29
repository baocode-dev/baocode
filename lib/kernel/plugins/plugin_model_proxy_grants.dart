import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../platform/data_dir.dart' show writeFileAtomically;

/// Persisted authorization state for a plugin's access to BaoCode's local
/// model proxy.
enum PluginModelProxyGrantState {
  /// The user approved access to [PluginModelProxyGrantRecord.providers].
  granted,

  /// The user explicitly refused or dismissed the prompt; do not auto-prompt
  /// again until the user toggles a provider on in plugin details.
  refused,
}

/// Persisted grant entry for one plugin. Never stores tokens or upstream keys.
class PluginModelProxyGrantRecord {
  const PluginModelProxyGrantRecord({
    required this.state,
    this.providers = const {},
  });

  final PluginModelProxyGrantState state;
  final Set<String> providers;

  Map<String, Object?> toJson() => {
    'state': state.name,
    'providers': providers.toList()..sort(),
  };

  static PluginModelProxyGrantRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final stateName = raw['state'];
    final state = switch (stateName) {
      'granted' => PluginModelProxyGrantState.granted,
      'refused' => PluginModelProxyGrantState.refused,
      _ => null,
    };
    if (state == null) return null;
    final rawProviders = raw['providers'];
    final providers = <String>{
      if (rawProviders is List)
        for (final entry in rawProviders)
          if (entry is String && entry.trim().isNotEmpty) entry.trim(),
    };
    return PluginModelProxyGrantRecord(state: state, providers: providers);
  }
}

/// Atomic JSON store for `<kernelsDir>/model_proxy_grants.json`.
///
/// Format:
/// ```json
/// { "version": 1, "grants": { "<pluginId>": { "state": "granted"|"refused", "providers": [...] } } }
/// ```
class PluginModelProxyGrantsStore {
  PluginModelProxyGrantsStore(String kernelsDir)
    : file = File(p.join(kernelsDir, 'model_proxy_grants.json'));

  final File file;
  final Map<String, PluginModelProxyGrantRecord> _grants = {};

  Map<String, PluginModelProxyGrantRecord> get entries =>
      Map.unmodifiable(_grants);

  PluginModelProxyGrantRecord? operator [](String pluginId) =>
      _grants[pluginId];

  Set<String> allowedProvidersOf(String pluginId) {
    final record = _grants[pluginId];
    if (record == null || record.state != PluginModelProxyGrantState.granted) {
      return const {};
    }
    return Set.unmodifiable(record.providers);
  }

  Future<void> load() async {
    _grants.clear();
    if (!await file.exists()) return;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final version = decoded['version'];
      if (version != 1) return;
      final rawGrants = decoded['grants'];
      if (rawGrants is! Map) return;
      for (final MapEntry(:key, :value) in rawGrants.entries) {
        if (key is! String || key.isEmpty) continue;
        final record = PluginModelProxyGrantRecord.tryFromJson(value);
        if (record != null) _grants[key] = record;
      }
    } on Object {
      // Corrupt grant files fail closed (no plugin is authorized).
      _grants.clear();
    }
  }

  Future<void> setGranted(String pluginId, Set<String> providers) async {
    if (providers.isEmpty) {
      _grants.remove(pluginId);
    } else {
      _grants[pluginId] = PluginModelProxyGrantRecord(
        state: PluginModelProxyGrantState.granted,
        providers: Set.of(providers),
      );
    }
    await save();
  }

  Future<void> setRefused(String pluginId) async {
    _grants[pluginId] = const PluginModelProxyGrantRecord(
      state: PluginModelProxyGrantState.refused,
    );
    await save();
  }

  Future<void> remove(String pluginId) async {
    if (_grants.remove(pluginId) == null) return;
    await save();
  }

  /// Removes provider IDs not in [existingProviderIds] from persisted grants.
  /// Any granted plugin left with zero providers is marked `refused` so future
  /// re-creation of a deleted provider ID cannot silently revive access.
  /// Returns the plugin IDs whose persisted entries changed.
  Future<Set<String>> pruneDeletedProviders(
    Set<String> existingProviderIds,
  ) async {
    final changed = <String>{};
    for (final MapEntry(key: pluginId, value: record)
        in _grants.entries.toList()) {
      if (record.state != PluginModelProxyGrantState.granted) continue;
      final live = record.providers.intersection(existingProviderIds);
      if (live.length == record.providers.length) continue;
      changed.add(pluginId);
      if (live.isEmpty) {
        _grants[pluginId] = const PluginModelProxyGrantRecord(
          state: PluginModelProxyGrantState.refused,
        );
      } else {
        _grants[pluginId] = PluginModelProxyGrantRecord(
          state: PluginModelProxyGrantState.granted,
          providers: live,
        );
      }
    }
    if (changed.isNotEmpty) await save();
    return changed;
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final payload = {
      'version': 1,
      'grants': {
        for (final id in (_grants.keys.toList()..sort()))
          id: _grants[id]!.toJson(),
      },
    };
    await writeFileAtomically(
      file,
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
  }
}
