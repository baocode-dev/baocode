import 'package:flutter/foundation.dart' show immutable;

import 'cron_expression.dart';

/// How a [ScheduledTask] is triggered.
enum ScheduleKind {
  /// Standard 5-field recurring cron schedule (`min hour dom month dow`).
  cron,

  /// Single future fire time (created via `--in <duration>` or `--at <iso>`).
  once,
}

/// Actionable validation or lookup failure for scheduler operations.
///
/// Messages are written directly for the agent/CLI user and never expose
/// internal Dart stack traces.
class ScheduleException implements Exception {
  const ScheduleException(this.message, {this.statusCode = 400});

  final String message;
  final int statusCode;

  @override
  String toString() => message;
}

/// Declarative trigger specification for a [ScheduledTask].
@immutable
class ScheduleSpec {
  ScheduleSpec.cron(String expression)
    : kind = ScheduleKind.cron,
      cronExpression = CronExpression.parse(expression),
      runAt = null;

  ScheduleSpec.once(DateTime at)
    : kind = ScheduleKind.once,
      cronExpression = null,
      runAt = at.isUtc ? at.toLocal() : at;

  final ScheduleKind kind;
  final CronExpression? cronExpression;
  final DateTime? runAt;

  /// Normalized 5-field cron string when [kind] is [ScheduleKind.cron].
  String? get cron => cronExpression?.source;

  /// Computes the next run time strictly after [after] for cron specs, or
  /// returns [runAt] for one-shot specs.
  DateTime? computeNextRun(DateTime after) => switch (kind) {
    ScheduleKind.cron => cronExpression!.nextRunAfter(after),
    ScheduleKind.once => runAt,
  };

  @override
  bool operator ==(Object other) =>
      other is ScheduleSpec &&
      other.kind == kind &&
      other.cron == cron &&
      other.runAt?.toUtc() == runAt?.toUtc();

  @override
  int get hashCode => Object.hash(kind, cron, runAt?.toUtc());
}

/// Persistent scheduled prompt managed by BaoCode's built-in scheduler.
///
/// The scheduler never executes arbitrary shell commands on its own; it only
/// dispatches [prompt] into a BaoCode `ChatSession`, preserving every session's
/// approval and permission boundaries.
@immutable
class ScheduledTask {
  const ScheduledTask({
    required this.id,
    required this.name,
    required this.prompt,
    required this.cwd,
    required this.spec,
    required this.createdAt,
    this.sessionId,
    this.newChat = false,
    this.model,
    this.effort,
    this.enabled = true,
    this.maxRuns,
    this.runCount = 0,
    this.lastRunAt,
    this.nextRunAt,
    this.lastError,
  });

  static const maxTasks = 200;
  static const maxPromptLength = 16384;
  static const maxNameLength = 120;
  static const maxModelOptionLength = 160;

  static const _unset = Object();

  final String id;
  final String name;
  final String prompt;
  final String cwd;
  final String? sessionId;
  final bool newChat;
  final String? model;
  final String? effort;
  final ScheduleSpec spec;
  final bool enabled;
  final int? maxRuns;
  final int runCount;
  final DateTime createdAt;
  final DateTime? lastRunAt;
  final DateTime? nextRunAt;
  final String? lastError;

  String? get cron => spec.cron;
  DateTime? get runAt => spec.runAt;
  ScheduleKind get kind => spec.kind;

  /// Effective run cap: one-shot tasks run at most once unless overridden.
  int? get effectiveMaxRuns =>
      kind == ScheduleKind.once ? (maxRuns ?? 1) : maxRuns;

  /// Whether this task has already completed all allowed runs.
  bool get isExhausted {
    final cap = effectiveMaxRuns;
    return cap != null && runCount >= cap;
  }

  ScheduledTask copyWith({
    String? name,
    String? prompt,
    String? cwd,
    Object? sessionId = _unset,
    bool? newChat,
    Object? model = _unset,
    Object? effort = _unset,
    ScheduleSpec? spec,
    bool? enabled,
    Object? maxRuns = _unset,
    int? runCount,
    DateTime? createdAt,
    Object? lastRunAt = _unset,
    Object? nextRunAt = _unset,
    Object? lastError = _unset,
  }) => ScheduledTask(
    id: id,
    name: name ?? this.name,
    prompt: prompt ?? this.prompt,
    cwd: cwd ?? this.cwd,
    sessionId: identical(sessionId, _unset)
        ? this.sessionId
        : sessionId as String?,
    newChat: newChat ?? this.newChat,
    model: identical(model, _unset) ? this.model : model as String?,
    effort: identical(effort, _unset) ? this.effort : effort as String?,
    spec: spec ?? this.spec,
    enabled: enabled ?? this.enabled,
    maxRuns: identical(maxRuns, _unset) ? this.maxRuns : maxRuns as int?,
    runCount: runCount ?? this.runCount,
    createdAt: createdAt ?? this.createdAt,
    lastRunAt: identical(lastRunAt, _unset)
        ? this.lastRunAt
        : lastRunAt as DateTime?,
    nextRunAt: identical(nextRunAt, _unset)
        ? this.nextRunAt
        : nextRunAt as DateTime?,
    lastError: identical(lastError, _unset)
        ? this.lastError
        : lastError as String?,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'prompt': prompt,
    'cwd': cwd,
    if (sessionId != null) 'sessionId': sessionId,
    'newChat': newChat,
    if (model != null) 'model': model,
    if (effort != null) 'effort': effort,
    'kind': kind.name,
    if (cron != null) 'cron': cron,
    if (runAt != null) 'runAt': runAt!.toUtc().toIso8601String(),
    'enabled': enabled,
    if (maxRuns != null) 'maxRuns': maxRuns,
    'runCount': runCount,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (lastRunAt != null) 'lastRunAt': lastRunAt!.toUtc().toIso8601String(),
    if (nextRunAt != null) 'nextRunAt': nextRunAt!.toUtc().toIso8601String(),
    if (lastError != null) 'lastError': lastError,
  };

  /// Deserializes a persisted task record, returning `null` if required fields
  /// are missing or corrupt.
  static ScheduledTask? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final prompt = raw['prompt'];
    final createdAtRaw = raw['createdAt'];
    if (id is! String ||
        id.trim().isEmpty ||
        prompt is! String ||
        prompt.trim().isEmpty ||
        createdAtRaw is! String) {
      return null;
    }
    final createdAt = DateTime.tryParse(createdAtRaw)?.toLocal();
    if (createdAt == null) return null;

    final cronRaw = raw['cron'];
    final runAtRaw = raw['runAt'];
    final ScheduleSpec spec;
    if (cronRaw is String && cronRaw.trim().isNotEmpty) {
      try {
        spec = ScheduleSpec.cron(cronRaw);
      } on FormatException {
        return null;
      }
    } else if (runAtRaw is String && runAtRaw.trim().isNotEmpty) {
      final parsedRunAt = DateTime.tryParse(runAtRaw)?.toLocal();
      if (parsedRunAt == null) return null;
      spec = ScheduleSpec.once(parsedRunAt);
    } else {
      return null;
    }

    final name = raw['name'] is String ? (raw['name']! as String).trim() : '';
    final cwd = raw['cwd'] is String ? (raw['cwd']! as String).trim() : '';
    final sessionIdRaw = raw['sessionId'];
    final sessionId = sessionIdRaw is String && sessionIdRaw.trim().isNotEmpty
        ? sessionIdRaw.trim()
        : null;
    final newChat = raw['newChat'] == true;
    final modelRaw = raw['model'];
    final model = modelRaw is String && modelRaw.trim().isNotEmpty
        ? modelRaw.trim()
        : null;
    final effortRaw = raw['effort'];
    final effort = effortRaw is String && effortRaw.trim().isNotEmpty
        ? effortRaw.trim()
        : null;
    final enabled = raw['enabled'] != false;
    final maxRuns = raw['maxRuns'] is num
        ? (raw['maxRuns']! as num).toInt()
        : null;
    final runCount = raw['runCount'] is num
        ? (raw['runCount']! as num).toInt().clamp(0, 1 << 30)
        : 0;
    final lastRunAt = raw['lastRunAt'] is String
        ? DateTime.tryParse(raw['lastRunAt']! as String)?.toLocal()
        : null;
    final nextRunAt = raw['nextRunAt'] is String
        ? DateTime.tryParse(raw['nextRunAt']! as String)?.toLocal()
        : null;
    final lastError =
        raw['lastError'] is String &&
            (raw['lastError']! as String).trim().isNotEmpty
        ? (raw['lastError']! as String).trim()
        : null;

    return ScheduledTask(
      id: id.trim(),
      name: name.isEmpty ? deriveName(prompt) : name,
      prompt: prompt,
      cwd: cwd,
      sessionId: sessionId,
      newChat: newChat,
      model: model,
      effort: effort,
      spec: spec,
      enabled: enabled,
      maxRuns: maxRuns != null && maxRuns > 0 ? maxRuns : null,
      runCount: runCount,
      createdAt: createdAt,
      lastRunAt: lastRunAt,
      nextRunAt: nextRunAt,
      lastError: lastError,
    );
  }

  /// Derives a concise single-line default name from [prompt].
  static String deriveName(String prompt) {
    final flat = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.length <= 48) return flat;
    return '${flat.substring(0, 47).trimRight()}…';
  }
}
