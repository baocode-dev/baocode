import 'package:flutter/foundation.dart';

/// Pipeline stage for a role in an [OrchestratorMode].
enum OrchestratorRoleStage {
  /// Parallel or single-writer implementation roles.
  build('build'),

  /// Review, testing, QA, or final verification roles.
  verify('verify');

  const OrchestratorRoleStage(this.id);

  final String id;

  static OrchestratorRoleStage parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return switch (value) {
      'verify' || 'review' || 'qa' => verify,
      _ => build,
    };
  }
}

/// How the coordinator (main conversation) selects its agent and model.
enum OrchestratorLeaderStrategy {
  /// Inherit whichever agent and model the user currently has active.
  inherit('inherit'),

  /// Pin the coordinator to a specific agent and model.
  fixed('fixed');

  const OrchestratorLeaderStrategy(this.id);

  final String id;

  static OrchestratorLeaderStrategy parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return value == 'fixed' ? fixed : inherit;
  }
}

/// File-edit permission level granted to a role.
enum OrchestratorRolePermission {
  /// Can edit files within its assigned `files_owned` scope.
  write('write'),

  /// Read-only inspection and command verification; never edits source files.
  readOnly('read_only'),

  /// May write only under `test/` (or test directories).
  testOnly('test_only');

  const OrchestratorRolePermission(this.id);

  final String id;

  /// Human-readable default label (Chinese fallback matching the prototype).
  String get defaultLabel => switch (this) {
    write => '可写',
    readOnly => '只读',
    testOnly => '只写 test/',
  };

  static OrchestratorRolePermission parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return switch (value) {
      'read_only' || 'readonly' || 'read-only' || '只读' => readOnly,
      'test_only' || 'testonly' || 'test-only' || '只写 test/' => testOnly,
      _ => write,
    };
  }
}

/// Concurrency/headcount policy for a role.
enum OrchestratorCountPolicy {
  fixedOne('fixed_1', maxCount: 1, isDynamic: false, defaultLabel: '固定 1 人'),
  upToTwo('up_to_2', maxCount: 2, isDynamic: true, defaultLabel: '按需最多 2 人'),
  upToThree('up_to_3', maxCount: 3, isDynamic: true, defaultLabel: '按需最多 3 人'),
  upToFour('up_to_4', maxCount: 4, isDynamic: true, defaultLabel: '按需最多 4 人');

  const OrchestratorCountPolicy(
    this.id, {
    required this.maxCount,
    required this.isDynamic,
    required this.defaultLabel,
  });

  final String id;
  final int maxCount;
  final bool isDynamic;
  final String defaultLabel;

  /// Compact badge label for role cards so tags never clip on narrow columns.
  String get compactLabel => switch (this) {
    fixedOne => '1人',
    upToTwo => '≤2人',
    upToThree => '≤3人',
    upToFour => '≤4人',
  };

  static OrchestratorCountPolicy parse(Object? raw) {
    if (raw is int) {
      return switch (raw) {
        <= 1 => fixedOne,
        2 => upToTwo,
        3 => upToThree,
        _ => upToFour,
      };
    }
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return switch (value) {
      'up_to_2' || '按需最多 2 人' || '2' => upToTwo,
      'up_to_3' || '按需最多 3 人' || '3' => upToThree,
      'up_to_4' || '按需最多 4 人' || '4' => upToFour,
      _ => fixedOne,
    };
  }
}

/// Generates a deterministic, filename- and JSON-safe role id from [name],
/// optionally deduplicating against [taken].
String generateOrchestratorRoleId(
  String name, {
  int fallbackIndex = 0,
  Set<String>? taken,
}) {
  final cleaned = name
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}_-]+', unicode: true), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final base = cleaned.isEmpty ? 'r${fallbackIndex + 1}' : cleaned;
  if (taken == null || !taken.contains(base)) return base;
  var suffix = 2;
  while (taken.contains('${base}_$suffix')) {
    suffix++;
  }
  return '${base}_$suffix';
}

/// Normalizes an agent/kernel display label to its canonical kernel/plugin id.
String canonicalOrchestratorAgentId(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty) return 'claude-code';
  if (value == 'claude-code' ||
      value == 'claude code' ||
      value == 'claude') {
    return 'claude-code';
  }
  if (value == 'codex' || value.contains('codex')) return 'codex';
  if (value == 'antigravity' || value == 'agy' || value.contains('gemini')) {
    return 'antigravity';
  }
  return value.replaceAll(RegExp(r'\s+'), '-');
}

/// Default display label for a canonical agent/kernel id.
String defaultOrchestratorAgentLabel(String agentId) {
  return switch (canonicalOrchestratorAgentId(agentId)) {
    'claude-code' => 'Claude Code',
    'codex' => 'Codex',
    'antigravity' => 'Antigravity',
    final other => other,
  };
}

/// Default effort/thinking levels offered when a kernel or plugin has not
/// reported model-specific effort options yet.
const List<String> defaultOrchestratorEffortOptions = [
  'low',
  'medium',
  'high',
  'xhigh',
];

/// Compact display label for an effort / thinking strength ID.
String formatOrchestratorEffortLabel(String raw) {
  final value = raw.trim().toLowerCase();
  return switch (value) {
    '' => '默认',
    'none' || 'off' => 'Off',
    'minimal' => 'Minimal',
    'low' => 'Low',
    'medium' || 'med' => 'Medium',
    'high' => 'High',
    'xhigh' || 'very_high' || 'very-high' => 'XHigh',
    'max' => 'Max',
    _ => raw.trim(),
  };
}

/// Strips redundant provider routing prefixes (e.g. `@provider/deepseek-v4.1-flash`
/// -> `deepseek-v4.1-flash`) and filters out placeholder tokens like `inherit`.
String formatOrchestratorShortModel(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'inherit') return '';
  return trimmed.replaceFirst(RegExp(r'^@[^/]+/'), '');
}

/// Formats model version + optional thinking effort as a compact single label
/// (e.g. `deepseek-v4.1-flash · XHigh` or `gpt-5.4-codex`), returning empty
/// when neither is known.
String formatOrchestratorModelAndEffort(String rawModel, String rawEffort) {
  final model = formatOrchestratorShortModel(rawModel);
  final effort = rawEffort.trim().isEmpty
      ? ''
      : formatOrchestratorEffortLabel(rawEffort);
  if (model.isEmpty) return effort;
  if (effort.isEmpty) return model;
  return '$model · $effort';
}

/// A selectable model belonging to an [OrchestratorAgentOption].
@immutable
class OrchestratorModelOption {
  const OrchestratorModelOption({
    required this.id,
    required this.label,
    this.description = '',
    this.efforts = const [],
    this.groupId = '',
    this.groupLabel = '',
  });

  final String id;
  final String label;
  final String description;

  /// Supported thinking/reasoning effort IDs for this model (empty = default).
  final List<String> efforts;

  /// Optional provider/source group ID and display label (e.g. custom upstream).
  final String groupId;
  final String groupLabel;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    if (description.isNotEmpty) 'description': description,
    if (efforts.isNotEmpty) 'efforts': efforts,
    if (groupId.isNotEmpty) 'groupId': groupId,
    if (groupLabel.isNotEmpty) 'groupLabel': groupLabel,
  };

  factory OrchestratorModelOption.fromJson(Map<Object?, Object?> json) {
    final id = '${json['id'] ?? ''}'.trim();
    final label = '${json['label'] ?? ''}'.trim();
    final rawEfforts = json['efforts'];
    return OrchestratorModelOption(
      id: id,
      label: label.isEmpty ? id : label,
      description: '${json['description'] ?? ''}'.trim(),
      efforts: rawEfforts is List
          ? [
              for (final e in rawEfforts)
                if (e is String && e.trim().isNotEmpty) e.trim(),
            ]
          : const [],
      groupId: '${json['groupId'] ?? ''}'.trim(),
      groupLabel: '${json['groupLabel'] ?? ''}'.trim(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorModelOption &&
      other.id == id &&
      other.label == label &&
      other.description == description &&
      listEquals(other.efforts, efforts) &&
      other.groupId == groupId &&
      other.groupLabel == groupLabel;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    description,
    Object.hashAll(efforts),
    groupId,
    groupLabel,
  );
}

/// An available agent/kernel and its discovered models for orchestration.
@immutable
class OrchestratorAgentOption {
  const OrchestratorAgentOption({
    required this.id,
    required this.label,
    required this.models,
    this.available = true,
    this.source = 'builtin',
  });

  final String id;
  final String label;
  final List<OrchestratorModelOption> models;
  final bool available;

  /// `'builtin'`, `'plugin'`, or `'provider'`.
  final String source;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'available': available,
    'source': source,
    'models': [for (final m in models) m.toJson()],
  };

  factory OrchestratorAgentOption.fromJson(Map<Object?, Object?> json) {
    final id = canonicalOrchestratorAgentId('${json['id'] ?? json['label']}');
    final rawLabel = '${json['label'] ?? ''}'.trim();
    final rawModels = json['models'] as List? ?? const [];
    return OrchestratorAgentOption(
      id: id,
      label: rawLabel.isEmpty ? defaultOrchestratorAgentLabel(id) : rawLabel,
      available: json['available'] != false,
      source: '${json['source'] ?? 'builtin'}',
      models: [
        for (final entry in rawModels)
          if (entry is Map)
            OrchestratorModelOption.fromJson(entry)
          else if (entry is String && entry.trim().isNotEmpty)
            OrchestratorModelOption(id: entry.trim(), label: entry.trim()),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorAgentOption &&
      other.id == id &&
      other.label == label &&
      other.available == available &&
      other.source == source &&
      listEquals(other.models, models);

  @override
  int get hashCode =>
      Object.hash(id, label, available, source, Object.hashAll(models));
}

/// Fallback target used when a member hits rate limits or quota exhaustion.
@immutable
class OrchestratorFallback {
  const OrchestratorFallback({
    required this.agentId,
    required this.agentLabel,
    required this.model,
  });

  final String agentId;
  final String agentLabel;
  final String model;

  String get displayLabel => '$agentLabel / $model';

  OrchestratorFallback copyWith({
    String? agentId,
    String? agentLabel,
    String? model,
  }) => OrchestratorFallback(
    agentId: agentId ?? this.agentId,
    agentLabel: agentLabel ?? this.agentLabel,
    model: model ?? this.model,
  );

  Map<String, Object?> toJson() => {
    'agentId': agentId,
    'agentLabel': agentLabel,
    'model': model,
  };

  static OrchestratorFallback? parse(Object? raw) {
    if (raw == null) return null;
    if (raw is Map) {
      final rawAgent = '${raw['agentId'] ?? raw['agent'] ?? ''}'.trim();
      final rawLabel = '${raw['agentLabel'] ?? raw['agent'] ?? ''}'.trim();
      final model = '${raw['model'] ?? ''}'.trim();
      if (rawAgent.isEmpty && rawLabel.isEmpty && model.isEmpty) return null;
      final agentId = canonicalOrchestratorAgentId(
        rawAgent.isNotEmpty ? rawAgent : rawLabel,
      );
      final agentLabel = rawLabel.isNotEmpty
          ? rawLabel
          : defaultOrchestratorAgentLabel(agentId);
      return OrchestratorFallback(
        agentId: agentId,
        agentLabel: agentLabel,
        model: model,
      );
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final slash = trimmed.indexOf('/');
      if (slash <= 0) {
        return OrchestratorFallback(
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: trimmed,
        );
      }
      final left = trimmed.substring(0, slash).trim();
      final right = trimmed.substring(slash + 1).trim();
      final agentId = canonicalOrchestratorAgentId(left);
      return OrchestratorFallback(
        agentId: agentId,
        agentLabel: left.isEmpty
            ? defaultOrchestratorAgentLabel(agentId)
            : left,
        model: right,
      );
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorFallback &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model;

  @override
  int get hashCode => Object.hash(agentId, agentLabel, model);
}

/// Configuration for the coordinator (main conversation) in an orchestration.
@immutable
class OrchestratorLeader {
  const OrchestratorLeader({
    this.strategy = OrchestratorLeaderStrategy.inherit,
    this.agentId = 'claude-code',
    this.agentLabel = 'Claude Code',
    this.model = 'claude-opus-4-6',
    this.effort = '',
  });

  final OrchestratorLeaderStrategy strategy;
  final String agentId;
  final String agentLabel;
  final String model;

  /// Optional reasoning/thinking strength (e.g. `'low'`, `'medium'`, `'high'`, `'xhigh'`).
  final String effort;

  OrchestratorLeader copyWith({
    OrchestratorLeaderStrategy? strategy,
    String? agentId,
    String? agentLabel,
    String? model,
    String? effort,
  }) => OrchestratorLeader(
    strategy: strategy ?? this.strategy,
    agentId: agentId ?? this.agentId,
    agentLabel: agentLabel ?? this.agentLabel,
    model: model ?? this.model,
    effort: effort ?? this.effort,
  );

  Map<String, Object?> toJson() => {
    'strategy': strategy.id,
    'agentId': agentId,
    'agentLabel': agentLabel,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
  };

  /// Minimal v2 `.scheduler` JSON representation of the coordinator leader.
  Map<String, Object?> toSchedulerJson() => {
    'strategy': strategy.id,
    if (strategy == OrchestratorLeaderStrategy.fixed) ...{
      'agent': agentId,
      'model': model,
      if (effort.isNotEmpty) 'effort': effort,
    },
  };

  factory OrchestratorLeader.fromJson(Map<Object?, Object?> json) {
    final strategy = OrchestratorLeaderStrategy.parse(
      json['strategy'] ?? json['mode'],
    );
    final rawAgent = '${json['agentId'] ?? json['agent'] ?? ''}'.trim();
    final rawLabel = '${json['agentLabel'] ?? json['agent'] ?? ''}'.trim();
    final agentId = canonicalOrchestratorAgentId(
      rawAgent.isNotEmpty ? rawAgent : rawLabel,
    );
    final agentLabel = rawLabel.isNotEmpty
        ? rawLabel
        : defaultOrchestratorAgentLabel(agentId);
    final model = '${json['model'] ?? 'claude-opus-4-6'}'.trim();
    final effort = '${json['effort'] ?? json['thinking'] ?? ''}'.trim();
    return OrchestratorLeader(
      strategy: strategy,
      agentId: agentId,
      agentLabel: agentLabel,
      model: model.isEmpty ? 'claude-opus-4-6' : model,
      effort: effort,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorLeader &&
      other.strategy == strategy &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.effort == effort;

  @override
  int get hashCode =>
      Object.hash(strategy, agentId, agentLabel, model, effort);
}

/// One role in a reusable [OrchestratorMode] pipeline.
@immutable
class OrchestratorRole {
  const OrchestratorRole({
    required this.id,
    required this.stage,
    required this.name,
    required this.duty,
    required this.agentId,
    required this.agentLabel,
    required this.model,
    this.effort = '',
    this.countPolicy = OrchestratorCountPolicy.fixedOne,
    this.permission = OrchestratorRolePermission.write,
    this.fallback,
  });

  final String id;
  final OrchestratorRoleStage stage;
  final String name;
  final String duty;
  final String agentId;
  final String agentLabel;
  final String model;

  /// Optional reasoning/thinking strength (e.g. `'low'`, `'medium'`, `'high'`, `'xhigh'`).
  final String effort;
  final OrchestratorCountPolicy countPolicy;
  final OrchestratorRolePermission permission;
  final OrchestratorFallback? fallback;

  OrchestratorRole copyWith({
    String? id,
    OrchestratorRoleStage? stage,
    String? name,
    String? duty,
    String? agentId,
    String? agentLabel,
    String? model,
    String? effort,
    OrchestratorCountPolicy? countPolicy,
    OrchestratorRolePermission? permission,
    OrchestratorFallback? fallback,
    bool clearFallback = false,
  }) => OrchestratorRole(
    id: id ?? this.id,
    stage: stage ?? this.stage,
    name: name ?? this.name,
    duty: duty ?? this.duty,
    agentId: agentId ?? this.agentId,
    agentLabel: agentLabel ?? this.agentLabel,
    model: model ?? this.model,
    effort: effort ?? this.effort,
    countPolicy: countPolicy ?? this.countPolicy,
    permission: permission ?? this.permission,
    fallback: clearFallback ? null : (fallback ?? this.fallback),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'stage': stage.id,
    'name': name,
    'duty': duty,
    'agentId': agentId,
    'agentLabel': agentLabel,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
    'countPolicy': countPolicy.id,
    'permission': permission.id,
    if (fallback != null) 'fallback': fallback!.toJson(),
  };

  /// Clean v2 `.scheduler` JSON representation (strips per-role `permission`
  /// and per-role `fallback`; top-level `fallback` is fixed to `"auto"`).
  Map<String, Object?> toSchedulerJson() => {
    'id': id,
    'name': name,
    'stage': stage.id,
    'agent': agentId,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
    'count': countPolicy.id,
    'duty': duty,
  };

  factory OrchestratorRole.fromJson(
    Map<Object?, Object?> json, {
    int fallbackIndex = 0,
  }) {
    final rawId = '${json['id'] ?? ''}'.trim();
    final explicitLabel = '${json['agentLabel'] ?? ''}'.trim();
    final rawAgent = '${json['agentId'] ?? json['agent'] ?? ''}'.trim();
    final agentId = canonicalOrchestratorAgentId(
      rawAgent.isNotEmpty ? rawAgent : explicitLabel,
    );
    final defaultLabel = defaultOrchestratorAgentLabel(agentId);
    final agentLabel = explicitLabel.isNotEmpty
        ? explicitLabel
        : (rawAgent.isEmpty ||
                  rawAgent.toLowerCase() == agentId ||
                  defaultLabel.toLowerCase() != agentId
              ? defaultLabel
              : rawAgent);
    final name = '${json['name'] ?? ''}'.trim();
    final model = '${json['model'] ?? ''}'.trim();
    final effort = '${json['effort'] ?? json['thinking'] ?? ''}'.trim();
    final stage = OrchestratorRoleStage.parse(json['stage']);
    final hasExplicitPermission =
        json['permission'] != null || json['perm'] != null;
    final resolvedName = name.isEmpty ? '角色 ${fallbackIndex + 1}' : name;
    final resolvedId = rawId.isEmpty
        ? generateOrchestratorRoleId(resolvedName, fallbackIndex: fallbackIndex)
        : rawId;
    return OrchestratorRole(
      id: resolvedId,
      stage: stage,
      name: resolvedName,
      duty: '${json['duty'] ?? ''}'.trim(),
      agentId: agentId,
      agentLabel: agentLabel,
      model: model,
      effort: effort,
      countPolicy: OrchestratorCountPolicy.parse(
        json['countPolicy'] ?? json['count_policy'] ?? json['count'],
      ),
      permission: hasExplicitPermission
          ? OrchestratorRolePermission.parse(json['permission'] ?? json['perm'])
          : (stage == OrchestratorRoleStage.verify
                ? OrchestratorRolePermission.readOnly
                : OrchestratorRolePermission.write),
      fallback: OrchestratorFallback.parse(json['fallback']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorRole &&
      other.id == id &&
      other.stage == stage &&
      other.name == name &&
      other.duty == duty &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.effort == effort &&
      other.countPolicy == countPolicy &&
      other.permission == permission &&
      other.fallback == fallback;

  @override
  int get hashCode => Object.hash(
    id,
    stage,
    name,
    duty,
    agentId,
    agentLabel,
    model,
    effort,
    countPolicy,
    permission,
    fallback,
  );
}

/// Execution guardrails configured on an [OrchestratorMode].
@immutable
class OrchestratorRules {
  const OrchestratorRules({
    this.reviewGate = true,
    this.isolateBranch = true,
    this.autoFallback = true,
    this.maxRejects = 3,
  });

  /// Require a verifier `review_pass` before merging build branches.
  final bool reviewGate;

  /// Automatically isolate parallel writers in separate Git worktree branches.
  final bool isolateBranch;

  /// Automatically hand over to configured role fallback on rate-limit/quota.
  final bool autoFallback;

  /// Maximum review rejection rounds before escalating to a human decision card.
  final int maxRejects;

  OrchestratorRules copyWith({
    bool? reviewGate,
    bool? isolateBranch,
    bool? autoFallback,
    int? maxRejects,
  }) => OrchestratorRules(
    reviewGate: reviewGate ?? this.reviewGate,
    isolateBranch: isolateBranch ?? this.isolateBranch,
    autoFallback: autoFallback ?? this.autoFallback,
    maxRejects: (maxRejects ?? this.maxRejects).clamp(1, 10),
  );

  Map<String, Object?> toJson() => {
    'reviewGate': reviewGate,
    'isolateBranch': isolateBranch,
    'autoFallback': autoFallback,
    'maxRejects': maxRejects,
  };

  /// Clean v2 `.scheduler` JSON representation (`snake_case`, no `auto_fallback`
  /// since top-level `"fallback": "auto"` governs failover).
  Map<String, Object?> toSchedulerJson() => {
    'review_gate': reviewGate,
    'isolate_branch': isolateBranch,
    'max_rejects': maxRejects,
  };

  factory OrchestratorRules.fromJson(Map<Object?, Object?> json) {
    final maxRejectsRaw = json['maxRejects'] ?? json['max_rejects'];
    final maxRejects = switch (maxRejectsRaw) {
      final num n => n.toInt().clamp(1, 10),
      final String s => (int.tryParse(s) ?? 3).clamp(1, 10),
      _ => 3,
    };
    return OrchestratorRules(
      reviewGate: (json['reviewGate'] ?? json['review_gate']) != false,
      isolateBranch:
          (json['isolateBranch'] ?? json['isolate_branch']) != false,
      autoFallback: (json['autoFallback'] ?? json['auto_fallback']) != false,
      maxRejects: maxRejects,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorRules &&
      other.reviewGate == reviewGate &&
      other.isolateBranch == isolateBranch &&
      other.autoFallback == autoFallback &&
      other.maxRejects == maxRejects;

  @override
  int get hashCode =>
      Object.hash(reviewGate, isolateBranch, autoFallback, maxRejects);
}

/// A saved, reusable Cross-Agent Orchestrator Mode listed in the bottom-left
/// mode dropdown beside `Agent`, `Ask`, and `Plan`.
@immutable
class OrchestratorMode {
  const OrchestratorMode({
    required this.id,
    required this.name,
    required this.description,
    this.leader = const OrchestratorLeader(),
    required this.roles,
    this.rules = const OrchestratorRules(),
    this.builtIn = false,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String description;
  final OrchestratorLeader leader;
  final List<OrchestratorRole> roles;
  final OrchestratorRules rules;
  final bool builtIn;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  List<OrchestratorRole> get buildRoles => [
    for (final role in roles)
      if (role.stage == OrchestratorRoleStage.build) role,
  ];

  List<OrchestratorRole> get verifyRoles => [
    for (final role in roles)
      if (role.stage == OrchestratorRoleStage.verify) role,
  ];

  /// Compact 1-line summary computed from [roles], e.g. `Codex 开发 · Antigravity 审查`.
  String get autoDescription => roles
      .map((r) => '${r.agentLabel.split(' ').first} ${r.name}')
      .join(' · ');

  OrchestratorMode copyWith({
    String? id,
    String? name,
    String? description,
    OrchestratorLeader? leader,
    List<OrchestratorRole>? roles,
    OrchestratorRules? rules,
    bool? builtIn,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) => OrchestratorMode(
    id: id ?? this.id,
    name: name ?? this.name,
    description: description ?? this.description,
    leader: leader ?? this.leader,
    roles: roles ?? this.roles,
    rules: rules ?? this.rules,
    builtIn: builtIn ?? this.builtIn,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'leader': leader.toJson(),
    'roles': [for (final role in roles) role.toJson()],
    'rules': rules.toJson(),
    if (builtIn) 'builtIn': true,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };

  factory OrchestratorMode.fromJson(Map<Object?, Object?> json) {
    final rawId = '${json['id'] ?? ''}'.trim();
    final rawName = '${json['name'] ?? ''}'.trim();
    final rawRoles = json['roles'] as List? ?? const [];
    final roles = <OrchestratorRole>[
      for (var i = 0; i < rawRoles.length; i++)
        if (rawRoles[i] is Map)
          OrchestratorRole.fromJson(
            rawRoles[i] as Map<Object?, Object?>,
            fallbackIndex: i,
          ),
    ];
    final leader = json['leader'] is Map
        ? OrchestratorLeader.fromJson(json['leader'] as Map<Object?, Object?>)
        : const OrchestratorLeader();
    final rules = json['rules'] is Map
        ? OrchestratorRules.fromJson(json['rules'] as Map<Object?, Object?>)
        : const OrchestratorRules();
    final rawDesc = '${json['description'] ?? json['desc'] ?? ''}'.trim();
    final temp = OrchestratorMode(
      id: rawId.isEmpty ? 'mode-${DateTime.now().millisecondsSinceEpoch}' : rawId,
      name: rawName.isEmpty ? '未命名编排模式' : rawName,
      description: rawDesc,
      leader: leader,
      roles: roles,
      rules: rules,
      builtIn: json['builtIn'] == true,
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
      updatedAt: json['updatedAt'] is String
          ? DateTime.tryParse(json['updatedAt'] as String)
          : null,
    );
    return rawDesc.isEmpty ? temp.copyWith(description: temp.autoDescription) : temp;
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorMode &&
      other.id == id &&
      other.name == name &&
      other.description == description &&
      other.leader == leader &&
      listEquals(other.roles, roles) &&
      other.rules == rules &&
      other.builtIn == builtIn;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    description,
    leader,
    Object.hashAll(roles),
    rules,
    builtIn,
  );
}

/// Live conversational blueprint state rendered inside the chat stream.
@immutable
class OrchestratorDraft {
  const OrchestratorDraft({
    required this.mode,
    this.isSaved = false,
    this.isEditingExisting = false,
    this.editingNodeId,
    this.highlightedNodeId,
    this.availableAgents = const [],
    this.validationWarnings = const [],
  });

  final OrchestratorMode mode;
  final bool isSaved;
  final bool isEditingExisting;

  /// `'leader'` or a role's [OrchestratorRole.id] currently expanded for inline
  /// tweaking inside the blueprint card.
  final String? editingNodeId;

  /// Recently updated node id for brief visual feedback.
  final String? highlightedNodeId;

  /// Available agents & models to populate inline dropdowns.
  final List<OrchestratorAgentOption> availableAgents;

  /// Non-blocking validation warnings (e.g. missing model or single role).
  final List<String> validationWarnings;

  Map<String, Object?> toJson() => {
    'mode': mode.toJson(),
    'isSaved': isSaved,
    'isEditingExisting': isEditingExisting,
    if (availableAgents.isNotEmpty)
      'availableAgents': [for (final a in availableAgents) a.toJson()],
    if (validationWarnings.isNotEmpty)
      'validationWarnings': validationWarnings,
  };

  factory OrchestratorDraft.fromJson(Map<Object?, Object?> json) {
    final rawMode = json['mode'];
    final mode = rawMode is Map
        ? OrchestratorMode.fromJson(rawMode)
        : const OrchestratorMode(
            id: 'mode-restored',
            name: '未命名编排模式',
            description: '',
            roles: [],
          );
    final rawAgents = json['availableAgents'];
    final agents = rawAgents is List
        ? [
            for (final item in rawAgents)
              if (item is Map) OrchestratorAgentOption.fromJson(item),
          ]
        : const <OrchestratorAgentOption>[];
    final rawWarnings = json['validationWarnings'];
    final warnings = rawWarnings is List
        ? [for (final w in rawWarnings) '$w']
        : const <String>[];
    return OrchestratorDraft(
      mode: mode,
      isSaved: json['isSaved'] == true,
      isEditingExisting: json['isEditingExisting'] == true,
      availableAgents: agents,
      validationWarnings: warnings,
    );
  }

  OrchestratorDraft copyWith({
    OrchestratorMode? mode,
    bool? isSaved,
    bool? isEditingExisting,
    String? editingNodeId,
    bool clearEditingNode = false,
    String? highlightedNodeId,
    bool clearHighlightedNode = false,
    List<OrchestratorAgentOption>? availableAgents,
    List<String>? validationWarnings,
  }) => OrchestratorDraft(
    mode: mode ?? this.mode,
    isSaved: isSaved ?? this.isSaved,
    isEditingExisting: isEditingExisting ?? this.isEditingExisting,
    editingNodeId: clearEditingNode
        ? null
        : (editingNodeId ?? this.editingNodeId),
    highlightedNodeId: clearHighlightedNode
        ? null
        : (highlightedNodeId ?? this.highlightedNodeId),
    availableAgents: availableAgents ?? this.availableAgents,
    validationWarnings: validationWarnings ?? this.validationWarnings,
  );

  @override
  bool operator ==(Object other) =>
      other is OrchestratorDraft &&
      other.mode == mode &&
      other.isSaved == isSaved &&
      other.isEditingExisting == isEditingExisting &&
      other.editingNodeId == editingNodeId &&
      other.highlightedNodeId == highlightedNodeId &&
      listEquals(other.availableAgents, availableAgents) &&
      listEquals(other.validationWarnings, validationWarnings);

  @override
  int get hashCode => Object.hash(
    mode,
    isSaved,
    isEditingExisting,
    editingNodeId,
    highlightedNodeId,
    Object.hashAll(availableAgents),
    Object.hashAll(validationWarnings),
  );
}
