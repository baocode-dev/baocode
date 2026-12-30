import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../util/json.dart';

/// Cached MCP capability & tool/resource/prompt schema for one server
/// `configFingerprint`.
///
/// Contains only public MCP protocol metadata (`initialize` result and
/// discovery lists) — never raw `env`, `headers`, URLs, or credentials.
class McpCachedSchema {
  const McpCachedSchema({
    required this.fingerprint,
    required this.cachedAt,
    required this.initResult,
    this.tools = const [],
    this.resources = const [],
    this.prompts = const [],
  });

  static McpCachedSchema? fromJson(Map<String, Object?> json) {
    final fingerprint = asText(json['fingerprint']);
    final cachedAtRaw = asText(json['cachedAt']);
    if (fingerprint == null || cachedAtRaw == null) return null;
    final cachedAt = DateTime.tryParse(cachedAtRaw)?.toUtc();
    if (cachedAt == null) return null;
    final initResult = asMap(json['initResult']);
    return McpCachedSchema(
      fingerprint: fingerprint,
      cachedAt: cachedAt,
      initResult: initResult,
      tools: [
        for (final item in asList(json['tools']))
          if (item is Map) asMap(item),
      ],
      resources: [
        for (final item in asList(json['resources']))
          if (item is Map) asMap(item),
      ],
      prompts: [
        for (final item in asList(json['prompts']))
          if (item is Map) asMap(item),
      ],
    );
  }

  final String fingerprint;
  final DateTime cachedAt;
  final Map<String, Object?> initResult;
  final List<Map<String, Object?>> tools;
  final List<Map<String, Object?>> resources;
  final List<Map<String, Object?>> prompts;

  Map<String, Object?> toJson() => {
    'fingerprint': fingerprint,
    'cachedAt': cachedAt.toUtc().toIso8601String(),
    'initResult': initResult,
    'tools': tools,
    'resources': resources,
    'prompts': prompts,
  };
}

/// Persistent schema cache keyed by canonical server `configFingerprint`.
///
/// Enables true lazy loading of stdio MCP servers: session startup serves
/// `initialize`, `tools/list`, `resources/list`, and `prompts/list` directly
/// from disk/memory with zero child processes spawned until a real `tools/call`
/// (or cache miss / explicit reconnect) arrives.
class McpSchemaCache {
  McpSchemaCache({
    this.filePath,
    this.ttl = defaultTtl,
    DateTime Function()? now,
  }) : _now = now ?? _utcNow {
    _load();
  }

  static const int formatVersion = 1;
  static const Duration defaultTtl = Duration(days: 7);
  static const int _maxEntries = 256;

  final String? filePath;
  final Duration ttl;
  final DateTime Function() _now;
  final Map<String, McpCachedSchema> _entries = {};
  int _writeSeq = 0;

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Number of entries currently loaded in memory (including unexpired ones).
  int get length => _entries.length;

  /// Returns the cached schema for [fingerprint] if present and within [ttl],
  /// otherwise `null`. Expired entries are evicted.
  McpCachedSchema? get(String fingerprint) {
    final entry = _entries[fingerprint];
    if (entry == null) return null;
    final age = _now().toUtc().difference(entry.cachedAt);
    if (age.isNegative || age > ttl) {
      _entries.remove(fingerprint);
      _persist();
      return null;
    }
    return entry;
  }

  /// Stores [schema] under [McpCachedSchema.fingerprint] and persists to disk.
  void put(McpCachedSchema schema) {
    _entries.remove(schema.fingerprint);
    _entries[schema.fingerprint] = schema;
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _persist();
  }

  /// Removes any cached schema for [fingerprint] and persists the change.
  void invalidate(String fingerprint) {
    if (_entries.remove(fingerprint) != null) {
      _persist();
    }
  }

  /// Clears all cached entries and persists the empty state.
  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    _persist();
  }

  void _load() {
    final path = filePath;
    if (path == null || path.isEmpty) return;
    final file = File(path);
    if (!file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      if (asInt(decoded['version']) != formatVersion) return;
      final rawEntries = asMap(decoded['entries']);
      final current = _now().toUtc();
      for (final MapEntry(:key, :value) in rawEntries.entries) {
        if (value is! Map) continue;
        final parsed = McpCachedSchema.fromJson(asMap(value));
        if (parsed == null || parsed.fingerprint != key) continue;
        final age = current.difference(parsed.cachedAt);
        if (!age.isNegative && age <= ttl) {
          _entries[key] = parsed;
        }
      }
    } on Object {
      // Corrupt or unreadable cache file: start fresh cleanly.
      _entries.clear();
    }
  }

  void _persist() {
    final path = filePath;
    if (path == null || path.isEmpty) return;
    try {
      final dir = Directory(p.dirname(path));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final payload = jsonEncode({
        'version': formatVersion,
        'entries': {
          for (final MapEntry(:key, :value) in _entries.entries)
            key: value.toJson(),
        },
      });
      final tmp = File('$path.tmp.$pid.${++_writeSeq}');
      tmp.writeAsStringSync(payload);
      try {
        tmp.renameSync(path);
      } on FileSystemException {
        // Windows rename can fail if target is temporarily open; replace best-effort.
        try {
          File(path).writeAsStringSync(payload);
        } finally {
          if (tmp.existsSync()) {
            try {
              tmp.deleteSync();
            } on Object {
              // Best-effort cleanup.
            }
          }
        }
      }
    } on Object {
      // Schema cache persistence is best-effort; never fail MCP calls on IO error.
    }
  }
}
