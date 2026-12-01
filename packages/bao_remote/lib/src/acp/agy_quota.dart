import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'agy_models.dart' show withAgyGeminiHome;
import 'agy_runtime.dart';

final _quotaSignInHintPattern = RegExp(
  r'auth(?:entication)?\s+required|log ?in|sign ?in|logged\s+out|not\s+authenticated',
  caseSensitive: false,
);

/// A single rate-limit bucket inside an [AgyQuotaGroup], e.g. the 5-hour or
/// weekly window reported by `agy --print /usage --output-format json`.
class AgyQuotaBucket {
  const AgyQuotaBucket({
    required this.id,
    required this.window,
    required this.name,
    required this.remainingFraction,
    this.resetTime,
    this.description,
  });

  factory AgyQuotaBucket.fromJson(Map<String, Object?> json) => AgyQuotaBucket(
    id: '${json['id'] ?? ''}',
    window: '${json['window'] ?? ''}',
    name: '${json['name'] ?? ''}',
    remainingFraction: switch (json['remaining_fraction']) {
      final num n => n.toDouble().clamp(0.0, 1.0),
      _ => 0.0,
    },
    resetTime: _parseResetTime(json['reset_time']),
    description: switch (json['description']) {
      final String s when s.trim().isNotEmpty => s.trim(),
      _ => null,
    },
  );

  final String id;

  /// Canonical window identifier from the CLI (`5h`, `weekly`, etc.).
  final String window;
  final String name;

  /// Remaining fraction in `[0.0, 1.0]`.
  final double remainingFraction;

  /// When this bucket resets (UTC or local), or `null` when unset / epoch 0.
  final DateTime? resetTime;
  final String? description;

  /// Consumed fraction in `[0.0, 1.0]`.
  double get usedFraction => (1.0 - remainingFraction).clamp(0.0, 1.0);

  Map<String, Object?> toJson() => {
    'id': id,
    'window': window,
    'name': name,
    'remaining_fraction': remainingFraction,
    if (resetTime != null) 'reset_time': resetTime!.toUtc().toIso8601String(),
    if (description != null) 'description': description,
  };

  @override
  bool operator ==(Object other) =>
      other is AgyQuotaBucket &&
      other.id == id &&
      other.window == window &&
      other.name == name &&
      other.remainingFraction == remainingFraction &&
      other.resetTime?.millisecondsSinceEpoch ==
          resetTime?.millisecondsSinceEpoch &&
      other.description == description;

  @override
  int get hashCode => Object.hash(
    id,
    window,
    name,
    remainingFraction,
    resetTime?.millisecondsSinceEpoch,
    description,
  );
}

/// A model group sharing quota buckets (e.g. `Gemini Models`,
/// `Claude and GPT models`).
class AgyQuotaGroup {
  const AgyQuotaGroup({
    required this.name,
    required this.buckets,
    this.description,
  });

  factory AgyQuotaGroup.fromJson(Map<String, Object?> json) {
    final buckets = [
      for (final item in json['buckets'] as List? ?? const [])
        if (item is Map) AgyQuotaBucket.fromJson(item.cast<String, Object?>()),
    ]..sort(_compareBuckets);
    return AgyQuotaGroup(
      name: '${json['name'] ?? ''}'.trim(),
      description: switch (json['description']) {
        final String s when s.trim().isNotEmpty => s.trim(),
        _ => null,
      },
      buckets: buckets,
    );
  }

  final String name;
  final String? description;
  final List<AgyQuotaBucket> buckets;

  Map<String, Object?> toJson() => {
    'name': name,
    if (description != null) 'description': description,
    'buckets': [for (final bucket in buckets) bucket.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is AgyQuotaGroup &&
      other.name == name &&
      other.description == description &&
      _bucketListEquals(other.buckets, buckets);

  @override
  int get hashCode => Object.hash(name, description, Object.hashAll(buckets));
}

/// Snapshot of Antigravity model quotas obtained via
/// `agy --print /usage --output-format json`.
class AgyQuota {
  const AgyQuota({
    required this.groups,
    required this.fetchedAt,
    this.description,
  });

  factory AgyQuota.fromJson(Map<String, Object?> json) => AgyQuota(
    groups: [
      for (final item in json['groups'] as List? ?? const [])
        if (item is Map) AgyQuotaGroup.fromJson(item.cast<String, Object?>()),
    ],
    fetchedAt: switch (json['fetched_at']) {
      final String s => DateTime.tryParse(s) ?? DateTime.now(),
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => DateTime.now(),
    },
    description: switch (json['description']) {
      final String s when s.trim().isNotEmpty => s.trim(),
      _ => null,
    },
  );

  final List<AgyQuotaGroup> groups;
  final DateTime fetchedAt;
  final String? description;

  bool get isEmpty => groups.every((group) => group.buckets.isEmpty);
  bool get isNotEmpty => !isEmpty;

  Map<String, Object?> toJson() => {
    'version': 1,
    'fetched_at': fetchedAt.toUtc().toIso8601String(),
    if (description != null) 'description': description,
    'groups': [for (final group in groups) group.toJson()],
  };
}

DateTime? _parseResetTime(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return null;
  final parsed = DateTime.tryParse(raw.trim());
  if (parsed == null) return null;
  // The CLI emits Unix epoch 0 (`1970-01-01T00:00:00Z`) for untouched buckets.
  if (parsed.millisecondsSinceEpoch <= 0) return null;
  return parsed;
}

int _windowRank(String window) => switch (window.toLowerCase()) {
  '5h' || 'five_hour' => 0,
  'daily' || '24h' || '1d' => 1,
  'weekly' || '7d' => 2,
  _ => 3,
};

int _compareBuckets(AgyQuotaBucket a, AgyQuotaBucket b) {
  final rank = _windowRank(a.window).compareTo(_windowRank(b.window));
  if (rank != 0) return rank;
  return a.id.compareTo(b.id);
}

bool _bucketListEquals(List<AgyQuotaBucket> a, List<AgyQuotaBucket> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Parses stdout from `agy --print /usage --output-format json`.
///
/// Returns `null` when the output is not a valid `/usage` JSON response.
/// Throws [AgyUnavailable] with `signIn: true` if the CLI explicitly reports
/// an authentication error.
AgyQuota? parseAgyUsageOutput(String stdout, {DateTime? now}) {
  final decoded = _decodeJsonEnvelope(stdout);
  if (decoded == null) return null;

  final status = '${decoded['status'] ?? ''}'.toUpperCase();
  if (status == 'ERROR') {
    final message = '${decoded['error'] ?? decoded['response'] ?? ''}'.trim();
    if (_quotaSignInHintPattern.hasMatch(message)) {
      throw AgyUnavailable(
        'Sign in to Antigravity',
        signIn: true,
        detail: message,
      );
    }
    throw AgyUnavailable(
      'Antigravity did not report quota',
      detail: message.isEmpty ? null : message,
    );
  }

  final command = decoded['command'];
  if (command is! Map) return null;
  final data = command['data'];
  if (data is! Map) return null;
  final rawGroups = data['groups'];
  if (rawGroups is! List) return null;

  final groups = [
    for (final item in rawGroups)
      if (item is Map) AgyQuotaGroup.fromJson(item.cast<String, Object?>()),
  ].where((g) => g.name.isNotEmpty && g.buckets.isNotEmpty).toList();

  return AgyQuota(
    groups: groups,
    fetchedAt: now ?? DateTime.now(),
    description: switch (data['description']) {
      final String s when s.trim().isNotEmpty => s.trim(),
      _ => null,
    },
  );
}

Map<String, Object?>? _decodeJsonEnvelope(String stdout) {
  final trimmed = stdout.trim();
  if (trimmed.isEmpty) return null;
  try {
    final direct = jsonDecode(trimmed);
    if (direct is Map) return direct.cast<String, Object?>();
  } on Object {
    // Fall back to scanning trailing lines in case the CLI wrote notices before
    // the JSON object.
  }
  final lines = trimmed.split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final line = lines[i].trim();
    if (!line.startsWith('{')) continue;
    try {
      final parsed = jsonDecode(line);
      if (parsed is Map) return parsed.cast<String, Object?>();
    } on Object {
      continue;
    }
  }
  return null;
}

/// Runs `agy --print /usage --output-format json` and returns the parsed quota
/// snapshot. This invokes only the official CLI's local `/usage` slash command
/// (`num_turns: 0`, no model inference, no token consumption).
Future<AgyQuota> runAgyQuota({
  required String executable,
  required Map<String, String> environment,
  String? geminiDir,
  Duration timeout = const Duration(seconds: 60),
}) => withAgyGeminiHome(
  environment: environment,
  geminiDir: geminiDir,
  action: (effectiveEnv) async {
    final ProcessResult result;
    try {
      result = await Process.run(
        executable,
        const ['--print', '/usage', '--output-format', 'json'],
        environment: {
          ...effectiveEnv,
          // `agy` only disables its background auto-updater on `'true'` (not
          // `'1'`); on Windows that updater spawns a visible console window.
          'AGY_CLI_DISABLE_AUTO_UPDATE': 'true',
        },
        includeParentEnvironment: Platform.isWindows,
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      ).timeout(timeout);
    } on TimeoutException {
      throw const AgyUnavailable(
        'Antigravity did not report its quota in time',
      );
    } on ProcessException catch (error) {
      throw AgyUnavailable(
        'Antigravity could not start',
        detail: error.message,
      );
    }

    final stdout = '${result.stdout}';
    final parsed = parseAgyUsageOutput(stdout);
    if (parsed != null && parsed.isNotEmpty) return parsed;

    final said = '$stdout\n${result.stderr}'.trim();
    if (_quotaSignInHintPattern.hasMatch(said)) {
      throw AgyUnavailable(
        'Sign in to Antigravity',
        signIn: true,
        detail: said,
      );
    }
    throw AgyUnavailable(
      'Antigravity reported no quota',
      detail: said.isEmpty ? null : said,
    );
  },
);

/// Disk persistence for the last successful `agy --print /usage` lookup under
/// `<root>/quota_cache.json`.
class AgyQuotaCache {
  AgyQuotaCache(this.root);

  final String root;

  File get file => File(p.join(root, 'quota_cache.json'));

  /// Reads the cached quota synchronously; returns `null` when absent, empty,
  /// or malformed.
  AgyQuota? readSync() {
    try {
      final target = file;
      if (!target.existsSync()) return null;
      final decoded = jsonDecode(target.readAsStringSync());
      if (decoded is! Map) return null;
      final parsed = AgyQuota.fromJson(decoded.cast<String, Object?>());
      if (parsed.isEmpty) return null;
      return parsed;
    } on Object {
      return null;
    }
  }

  /// Writes [quota] atomically (temp file + rename). Best-effort.
  Future<void> write(AgyQuota quota) async {
    try {
      final dir = Directory(root);
      if (!dir.existsSync()) await dir.create(recursive: true);
      final target = file;
      final temp = File('${target.path}.tmp.$pid');
      await temp.writeAsString(jsonEncode(quota.toJson()));
      await temp.rename(target.path);
    } on Object {
      // Best-effort persistence.
    }
  }

  /// Removes any cached quota file (e.g. on sign-out).
  Future<void> clear() async {
    try {
      final target = file;
      if (target.existsSync()) await target.delete();
    } on Object {
      // Best-effort cleanup.
    }
  }
}
