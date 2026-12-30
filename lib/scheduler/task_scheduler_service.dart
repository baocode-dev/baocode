import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ChangeNotifier, debugPrint;

import '../remote/remote_location.dart';
import 'cron_expression.dart';
import 'scheduled_task.dart';

/// Persistence backend for [TaskSchedulerService].
abstract interface class ScheduleStore {
  Future<List<ScheduledTask>> load();
  Future<void> save(List<ScheduledTask> tasks);
}

/// In-memory [ScheduleStore] used in tests and non-IO environments.
class MemoryScheduleStore implements ScheduleStore {
  MemoryScheduleStore([List<ScheduledTask> initial = const []])
    : _saved = List<ScheduledTask>.of(initial);

  List<ScheduledTask> _saved;

  List<ScheduledTask> get saved => List.unmodifiable(_saved);

  @override
  Future<List<ScheduledTask>> load() async => List<ScheduledTask>.of(_saved);

  @override
  Future<void> save(List<ScheduledTask> tasks) async {
    _saved = List<ScheduledTask>.of(tasks);
  }
}

/// Result of attempting to dispatch a due [ScheduledTask] into BaoCode.
enum ScheduleDispatchOutcome {
  /// The formatted prompt was accepted by the target (or newly created) session.
  delivered,

  /// The target session is currently streaming, loading history, or awaiting
  /// user input; the scheduler should keep the task pending and retry later
  /// without incrementing [ScheduledTask.runCount].
  deferredBusy,

  /// Delivery failed with an error (e.g. target session permanently removed).
  failed,
}

typedef ScheduleDispatchResult = ({
  ScheduleDispatchOutcome outcome,
  String? error,
});

/// Delivers [formattedPrompt] for [task] into a BaoCode `ChatSession`.
typedef ScheduleDispatcher = Future<ScheduleDispatchResult> Function(
  ScheduledTask task,
  String formattedPrompt,
);

/// Observer notified after a scheduled task dispatch settles as
/// [ScheduleDispatchOutcome.delivered] or [ScheduleDispatchOutcome.failed].
typedef ScheduleRunListener = void Function(
  ScheduledTask task,
  ScheduleDispatchResult result,
);

/// BaoCode's built-in persistent task scheduler engine.
///
/// Maintains a single wall-clock-aware [Timer] aimed at the nearest upcoming
/// [ScheduledTask.nextRunAt] (re-checking at most once per minute so laptop
/// sleep/wake never delays overdue tasks, while consuming zero CPU when idle).
class TaskSchedulerService extends ChangeNotifier {
  TaskSchedulerService({
    required this._store,
    this._dispatcher,
    DateTime Function()? clock,
    this.busyRetryDelay = const Duration(seconds: 5),
    this.maxTimerSlice = const Duration(minutes: 1),
  }) : _clock = clock ?? DateTime.now;

  final ScheduleStore _store;
  final DateTime Function() _clock;
  final Duration busyRetryDelay;
  final Duration maxTimerSlice;

  final Map<String, ScheduledTask> _tasks = {};
  final Map<String, DateTime> _deferredRetryAt = {};
  final Map<String, DateTime> _pendingManualRuns = {};
  final Map<String, int> _taskRevisions = {};
  final Set<String> _inFlight = {};
  final Set<ScheduleRunListener> _runListeners = {};
  final math.Random _random = math.Random.secure();

  ScheduleDispatcher? _dispatcher;
  Timer? _timer;
  bool _loaded = false;
  bool _disposed = false;
  bool _tickRunning = false;
  bool _recheckRequested = false;
  Future<void> _persistChain = Future.value();

  /// Whether [load] has finished reading persisted schedules.
  bool get loaded => _loaded;

  /// Active dispatcher delivering due prompts into BaoCode sessions.
  ScheduleDispatcher? get dispatcher => _dispatcher;
  set dispatcher(ScheduleDispatcher? value) {
    _dispatcher = value;
    if (!_disposed && _loaded && value != null) {
      _arm();
    }
  }

  /// Snapshot of all tasks ordered by creation time (newest last).
  List<ScheduledTask> get tasks => List.unmodifiable(_tasks.values);

  /// Registers [listener] to observe settled dispatch outcomes (delivered or
  /// failed; `deferredBusy` retries do not trigger it).
  void addRunListener(ScheduleRunListener listener) {
    _runListeners.add(listener);
  }

  /// Removes a previously registered [listener].
  void removeRunListener(ScheduleRunListener listener) {
    _runListeners.remove(listener);
  }

  void _emitRun(ScheduledTask task, ScheduleDispatchResult result) {
    if (result.outcome == ScheduleDispatchOutcome.deferredBusy) return;
    for (final listener in List.of(_runListeners)) {
      try {
        listener(task, result);
      } on Object catch (error) {
        debugPrint('ScheduleRunListener failed: $error');
      }
    }
  }

  /// Formats the prompt delivered to a `ChatSession` when [task] fires.
  static String formatDispatchPrompt(ScheduledTask task) {
    final label = task.name.trim().isEmpty ? task.id : task.name.trim();
    return '[Scheduled Task ${task.id}: $label]\n\n${task.prompt}';
  }

  /// Loads persisted schedules from [_store], recomputing [nextRunAt] across
  /// app restarts and arming the scheduler timer.
  Future<void> load() async {
    final loadedTasks = await _store.load();
    if (_disposed) return;
    final now = _localNow();
    var mutated = false;
    _tasks.clear();
    _deferredRetryAt.clear();
    _pendingManualRuns.clear();
    _taskRevisions.clear();

    for (final raw in loadedTasks) {
      if (_tasks.containsKey(raw.id)) continue;
      final reconciled = _reconcileOnLoad(raw, now);
      if (reconciled != raw) mutated = true;
      _tasks[reconciled.id] = reconciled;
    }

    _loaded = true;
    if (mutated) {
      await _persist();
    }
    _arm();
    _notify();
  }

  ScheduledTask _reconcileOnLoad(ScheduledTask task, DateTime now) {
    if (!task.enabled) {
      return task.nextRunAt == null ? task : task.copyWith(nextRunAt: null);
    }
    if (task.isExhausted) {
      return task.copyWith(enabled: false, nextRunAt: null);
    }
    switch (task.kind) {
      case ScheduleKind.cron:
        final next = task.spec.computeNextRun(now);
        if (next == null) {
          return task.copyWith(
            enabled: false,
            nextRunAt: null,
            lastError:
                'Cron expression "${task.cron}" has no upcoming calendar match.',
          );
        }
        return task.copyWith(nextRunAt: next);
      case ScheduleKind.once:
        final target = task.runAt!;
        final effectiveNext = target.isAfter(now) ? target : now;
        return task.copyWith(nextRunAt: effectiveNext);
    }
  }

  /// Sentinel distinguishing an omitted optional parameter from an explicit
  /// `null` clear in [updateTask].
  static const unset = Object();

  /// Creates, validates, persists, and schedules a new task.
  Future<ScheduledTask> createTask({
    String? cron,
    String? delay,
    String? runAt,
    required String prompt,
    String? name,
    int? maxRuns,
    bool newChat = false,
    String cwd = '',
    String? sessionId,
    String? model,
    String? effort,
  }) async {
    if (_disposed) {
      throw const ScheduleException(
        'Scheduler is shutting down and cannot create new tasks.',
        statusCode: 503,
      );
    }
    if (_tasks.length >= ScheduledTask.maxTasks) {
      throw const ScheduleException(
        'Maximum of ${ScheduledTask.maxTasks} scheduled tasks reached. '
        'Delete an existing task first with: baocode-schedule delete <id>.',
        statusCode: 409,
      );
    }

    final trimmedPrompt = prompt.trim();
    if (trimmedPrompt.isEmpty) {
      throw const ScheduleException(
        'Missing required --prompt text. Pass a non-empty prompt to deliver '
        'when the schedule fires.',
      );
    }
    if (trimmedPrompt.length > ScheduledTask.maxPromptLength) {
      throw ScheduleException(
        'Prompt is too long (${trimmedPrompt.length} chars; maximum is '
        '${ScheduledTask.maxPromptLength}). Shorten --prompt and try again.',
      );
    }

    if (maxRuns != null && maxRuns < 1) {
      throw ScheduleException(
        'Invalid --max-runs value "$maxRuns": must be a positive integer >= 1.',
      );
    }

    final trimmedCwd = cwd.trim();
    if (trimmedCwd.isNotEmpty && RemoteLocation.isRemote(trimmedCwd)) {
      throw ScheduleException(
        'Remote working directory "$trimmedCwd" is not supported for local '
        'scheduled tasks. Use a local path instead.',
      );
    }

    final hasCron = cron != null && cron.trim().isNotEmpty;
    final hasDelay = delay != null && delay.trim().isNotEmpty;
    final hasRunAt = runAt != null && runAt.trim().isNotEmpty;
    final triggerCount =
        (hasCron ? 1 : 0) + (hasDelay ? 1 : 0) + (hasRunAt ? 1 : 0);
    if (triggerCount != 1) {
      throw const ScheduleException(
        'Specify exactly one trigger: --cron "<5-field>", --in <duration>, '
        'or --at <ISO8601>.',
      );
    }

    final now = _localNow();
    final ScheduleSpec spec;
    final DateTime nextRunAt;
    try {
      if (hasCron) {
        spec = ScheduleSpec.cron(cron);
        final computed = spec.computeNextRun(now);
        if (computed == null) {
          throw ScheduleException(
            'Cron expression "${spec.cron}" never matches a valid calendar '
            'date (e.g. February 30). Fix the date fields and retry.',
          );
        }
        nextRunAt = computed;
      } else if (hasDelay) {
        final duration = ScheduleTimeParser.parseRelativeDelay(delay);
        final target = now.add(duration);
        spec = ScheduleSpec.once(target);
        nextRunAt = target;
      } else {
        final target = ScheduleTimeParser.parseAbsoluteTime(runAt!, now: now);
        spec = ScheduleSpec.once(target);
        nextRunAt = target;
      }
    } on FormatException catch (error) {
      throw ScheduleException(error.message);
    }

    final cleanName = _sanitizeName(name, trimmedPrompt);
    final cleanSessionId = newChat ? null : _nonEmptyTrimmed(sessionId);
    final cleanModel = _validateModelOption(model, '--model');
    final cleanEffort = _validateModelOption(effort, '--effort');
    if (!newChat && (cleanModel != null || cleanEffort != null)) {
      throw const ScheduleException(
        '--model and --effort are only supported with --new-chat. Pass '
        '--new-chat to start a fresh chat with a custom model or effort, or '
        'omit --model/--effort.',
      );
    }
    if (!newChat && cleanSessionId == null) {
      throw const ScheduleException(
        'Could not determine the target BaoCode session ID. Pass '
        '--session <id> (or set BAOCODE_SESSION_ID), or pass --new-chat to '
        'start a fresh chat when the schedule fires.',
      );
    }
    final task = ScheduledTask(
      id: _generateId(),
      name: cleanName,
      prompt: trimmedPrompt,
      cwd: trimmedCwd,
      sessionId: cleanSessionId,
      newChat: newChat,
      model: cleanModel,
      effort: cleanEffort,
      spec: spec,
      enabled: true,
      maxRuns: maxRuns,
      runCount: 0,
      createdAt: now,
      nextRunAt: nextRunAt,
    );

    _tasks[task.id] = task;
    await _persist();
    _arm();
    _notify();
    return task;
  }

  /// Updates an existing scheduled task in place, preserving its [id],
  /// [ScheduledTask.createdAt], and [ScheduledTask.lastRunAt].
  ///
  /// Pass `model: null` / `effort: null` to explicitly clear overrides back to
  /// the workspace default; omit them (leaving [unset]) to keep the existing
  /// values.
  Future<ScheduledTask> updateTask(
    String id, {
    String? cron,
    String? delay,
    String? runAt,
    required String prompt,
    String? name,
    int? maxRuns,
    required bool newChat,
    String cwd = '',
    String? sessionId,
    Object? model = unset,
    Object? effort = unset,
    bool? enabled,
  }) async {
    if (_disposed) {
      throw const ScheduleException(
        'Scheduler is shutting down and cannot update tasks.',
        statusCode: 503,
      );
    }
    final existing = _requireTask(id);

    final trimmedPrompt = prompt.trim();
    if (trimmedPrompt.isEmpty) {
      throw const ScheduleException(
        'Missing required --prompt text. Pass a non-empty prompt to deliver '
        'when the schedule fires.',
      );
    }
    if (trimmedPrompt.length > ScheduledTask.maxPromptLength) {
      throw ScheduleException(
        'Prompt is too long (${trimmedPrompt.length} chars; maximum is '
        '${ScheduledTask.maxPromptLength}). Shorten --prompt and try again.',
      );
    }
    if (maxRuns != null && maxRuns < 1) {
      throw ScheduleException(
        'Invalid --max-runs value "$maxRuns": must be a positive integer >= 1.',
      );
    }

    final trimmedCwd = cwd.trim();
    if (trimmedCwd.isNotEmpty && RemoteLocation.isRemote(trimmedCwd)) {
      throw ScheduleException(
        'Remote working directory "$trimmedCwd" is not supported for local '
        'scheduled tasks. Use a local path instead.',
      );
    }

    final hasCron = cron != null && cron.trim().isNotEmpty;
    final hasDelay = delay != null && delay.trim().isNotEmpty;
    final hasRunAt = runAt != null && runAt.trim().isNotEmpty;
    final triggerCount =
        (hasCron ? 1 : 0) + (hasDelay ? 1 : 0) + (hasRunAt ? 1 : 0);
    if (triggerCount != 1) {
      throw const ScheduleException(
        'Specify exactly one trigger: --cron "<5-field>", --in <duration>, '
        'or --at <ISO8601>.',
      );
    }

    final nextEnabled = enabled ?? existing.enabled;
    final now = _localNow();
    final ScheduleSpec spec;
    DateTime? nextRunAt;
    try {
      if (hasCron) {
        spec = ScheduleSpec.cron(cron);
        final computed = spec.computeNextRun(now);
        if (computed == null) {
          throw ScheduleException(
            'Cron expression "${spec.cron}" never matches a valid calendar '
            'date (e.g. February 30). Fix the date fields and retry.',
          );
        }
        nextRunAt = nextEnabled ? computed : null;
      } else if (hasDelay) {
        final duration = ScheduleTimeParser.parseRelativeDelay(delay);
        final target = now.add(duration);
        spec = ScheduleSpec.once(target);
        nextRunAt = nextEnabled ? target : null;
      } else {
        final parsedRaw = DateTime.tryParse(runAt!.trim())?.toLocal();
        final unchangedOnce =
            existing.kind == ScheduleKind.once &&
            parsedRaw != null &&
            existing.runAt != null &&
            parsedRaw.toUtc() == existing.runAt!.toUtc();
        if (unchangedOnce) {
          spec = existing.spec;
          nextRunAt = nextEnabled
              ? (existing.runAt!.isAfter(now) ? existing.runAt! : now)
              : null;
        } else {
          final target = ScheduleTimeParser.parseAbsoluteTime(runAt, now: now);
          spec = ScheduleSpec.once(target);
          nextRunAt = nextEnabled ? target : null;
        }
      }
    } on FormatException catch (error) {
      throw ScheduleException(error.message);
    }

    final cleanName = _sanitizeName(name, trimmedPrompt);
    final cleanSessionId = newChat ? null : _nonEmptyTrimmed(sessionId);
    final modelProvided = !identical(model, unset);
    final effortProvided = !identical(effort, unset);
    final parsedModel = modelProvided
        ? _validateModelOptionArg(model, '--model')
        : existing.model;
    final parsedEffort = effortProvided
        ? _validateModelOptionArg(effort, '--effort')
        : existing.effort;
    if (!newChat &&
        ((modelProvided && parsedModel != null) ||
            (effortProvided && parsedEffort != null))) {
      throw const ScheduleException(
        '--model and --effort are only supported with --new-chat. Pass '
        '--new-chat to start a fresh chat with a custom model or effort, or '
        'omit --model/--effort.',
      );
    }
    final cleanModel = newChat ? parsedModel : null;
    final cleanEffort = newChat ? parsedEffort : null;
    if (!newChat && cleanSessionId == null) {
      throw const ScheduleException(
        'Could not determine the target BaoCode session ID. Pass '
        '--session <id> (or set BAOCODE_SESSION_ID), or pass --new-chat to '
        'start a fresh chat when the schedule fires.',
      );
    }

    // Rescheduling a one-shot task to a fresh target resets its run counter so
    // it can actually fire at the new time.
    final resetRunCount =
        spec.kind == ScheduleKind.once && spec != existing.spec;
    final nextRunCount = resetRunCount ? 0 : existing.runCount;
    final effectiveCap = spec.kind == ScheduleKind.once
        ? (maxRuns ?? 1)
        : maxRuns;
    if (nextEnabled && effectiveCap != null && nextRunCount >= effectiveCap) {
      throw ScheduleException(
        'Task has already run $nextRunCount time(s); raise max runs above '
        '$nextRunCount or leave it unlimited to keep the task active.',
      );
    }

    final updated = existing.copyWith(
      name: cleanName,
      prompt: trimmedPrompt,
      cwd: trimmedCwd,
      sessionId: cleanSessionId,
      newChat: newChat,
      model: cleanModel,
      effort: cleanEffort,
      spec: spec,
      enabled: nextEnabled,
      maxRuns: maxRuns,
      runCount: nextRunCount,
      nextRunAt: nextRunAt,
      lastError: null,
    );

    _tasks[updated.id] = updated;
    _bumpRevision(updated.id);
    _deferredRetryAt.remove(updated.id);
    _pendingManualRuns.remove(updated.id);
    await _persist();
    _arm();
    _notify();
    return updated;
  }

  /// Dispatches an existing task immediately without waiting for [nextRunAt].
  ///
  /// Preserves paused state if the task is currently paused and preserves any
  /// future [ScheduledTask.nextRunAt] for recurring schedules. If the target
  /// session is busy (`deferredBusy`), queues a one-off manual retry that fires
  /// automatically when [wakeSoon] signals session idle (or after
  /// [busyRetryDelay]).
  Future<ScheduleDispatchResult> runTaskNow(String id) async {
    if (_disposed) {
      return const (
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Scheduler is shutting down.',
      );
    }
    final task = _requireTask(id);
    final dispatcher = _dispatcher;
    if (dispatcher == null) {
      return const (
        outcome: ScheduleDispatchOutcome.failed,
        error: 'Scheduler dispatcher is not ready.',
      );
    }
    if (_inFlight.contains(task.id)) {
      return const (outcome: ScheduleDispatchOutcome.deferredBusy, error: null);
    }

    final dispatchRevision = _revisionOf(task.id);
    _inFlight.add(task.id);
    ScheduleDispatchResult result;
    try {
      result = await dispatcher(task, formatDispatchPrompt(task));
    } on Object catch (error) {
      result = (outcome: ScheduleDispatchOutcome.failed, error: '$error');
    } finally {
      _inFlight.remove(task.id);
    }
    if (_disposed) return result;

    final latest = _tasks[task.id];
    if (latest == null || _revisionOf(latest.id) != dispatchRevision) {
      // Re-arm in case an update/reschedule happened while this task was in
      // _inFlight and _arm() skipped it.
      _arm();
      return result;
    }

    final finishedAt = _localNow();
    final changed = _applyManualDispatchOutcome(latest, result, finishedAt);
    if (changed && !_disposed) {
      await _persist();
      _arm();
      _notify();
    } else if (!_disposed) {
      _arm();
    }
    if (!_disposed) {
      final updated = _tasks[latest.id] ?? latest;
      _emitRun(updated, result);
    }
    return result;
  }

  bool _applyManualDispatchOutcome(
    ScheduledTask latest,
    ScheduleDispatchResult result,
    DateTime finishedAt,
  ) {
    switch (result.outcome) {
      case ScheduleDispatchOutcome.delivered:
        _pendingManualRuns.remove(latest.id);
        final nextCount = latest.runCount + 1;
        final cap = latest.effectiveMaxRuns;
        final reachedCap = cap != null && nextCount >= cap;
        var stillEnabled = latest.enabled && !reachedCap;
        DateTime? nextRun;
        String? nextError;
        if (stillEnabled) {
          if (latest.kind == ScheduleKind.cron) {
            if (latest.nextRunAt != null &&
                latest.nextRunAt!.isAfter(finishedAt)) {
              // Preserve the upcoming scheduled cadence when a manual run
              // fires ahead of schedule.
              nextRun = latest.nextRunAt;
            } else {
              // Overdue scheduled task was manually fulfilled: advance to the
              // next future occurrence and clear any stale retry marker.
              _deferredRetryAt.remove(latest.id);
              nextRun = latest.spec.computeNextRun(finishedAt);
              if (nextRun == null) {
                stillEnabled = false;
                nextError =
                    'Cron expression "${latest.cron}" has no upcoming match.';
              }
            }
          } else {
            _deferredRetryAt.remove(latest.id);
            stillEnabled = false;
            nextRun = null;
          }
        } else {
          _deferredRetryAt.remove(latest.id);
        }
        _tasks[latest.id] = latest.copyWith(
          runCount: nextCount,
          lastRunAt: finishedAt,
          nextRunAt: nextRun,
          enabled: stillEnabled,
          lastError: nextError,
        );
        return true;

      case ScheduleDispatchOutcome.deferredBusy:
        _pendingManualRuns[latest.id] = finishedAt.add(busyRetryDelay);
        return false;

      case ScheduleDispatchOutcome.failed:
        _pendingManualRuns.remove(latest.id);
        final message =
            _nonEmptyTrimmed(result.error) ?? 'Failed to deliver task.';
        _tasks[latest.id] = latest.copyWith(lastError: message);
        return true;
    }
  }

  /// Lists tasks, optionally filtered to [sessionId] unless [includeAll] is
  /// true or [sessionId] is null/empty.
  List<ScheduledTask> listTasks({String? sessionId, bool includeAll = false}) {
    final filterId = _nonEmptyTrimmed(sessionId);
    final result = [
      for (final task in _tasks.values)
        if (includeAll || filterId == null || task.sessionId == filterId) task,
    ];
    result.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return List.unmodifiable(result);
  }

  /// Looks up a single task by [id], or `null` if not found.
  ScheduledTask? getTask(String id) => _tasks[id.trim()];

  /// Pauses a scheduled task by [id].
  Future<ScheduledTask> pauseTask(String id) async {
    final task = _requireTask(id);
    if (!task.enabled && task.nextRunAt == null) return task;
    final updated = task.copyWith(enabled: false, nextRunAt: null);
    _tasks[task.id] = updated;
    _bumpRevision(task.id);
    _deferredRetryAt.remove(task.id);
    _pendingManualRuns.remove(task.id);
    await _persist();
    _arm();
    _notify();
    return updated;
  }

  /// Resumes a paused scheduled task by [id], recomputing [nextRunAt].
  Future<ScheduledTask> resumeTask(String id) async {
    final task = _requireTask(id);
    if (task.isExhausted) {
      throw ScheduleException(
        'Scheduled task "${task.id}" has already completed its maximum '
        '${task.effectiveMaxRuns} run(s) and cannot be resumed. Create a new '
        'schedule instead.',
      );
    }
    final now = _localNow();
    final DateTime? next;
    switch (task.kind) {
      case ScheduleKind.cron:
        next = task.spec.computeNextRun(now);
        if (next == null) {
          throw ScheduleException(
            'Cron expression "${task.cron}" has no upcoming calendar match.',
          );
        }
      case ScheduleKind.once:
        final target = task.runAt!;
        if (!target.isAfter(now)) {
          throw ScheduleException(
            'One-shot task "${task.id}" target time '
            '(${target.toIso8601String()}) is already in the past. Create a '
            'new schedule with --in or --at instead.',
          );
        }
        next = target;
    }

    final updated = task.copyWith(
      enabled: true,
      nextRunAt: next,
      lastError: null,
    );
    _tasks[task.id] = updated;
    _bumpRevision(task.id);
    _deferredRetryAt.remove(task.id);
    await _persist();
    _arm();
    _notify();
    return updated;
  }

  /// Permanently deletes a scheduled task by [id].
  Future<void> deleteTask(String id) async {
    final task = _requireTask(id);
    _tasks.remove(task.id);
    _deferredRetryAt.remove(task.id);
    _pendingManualRuns.remove(task.id);
    _taskRevisions.remove(task.id);
    await _persist();
    _arm();
    _notify();
  }

  /// Nudges the scheduler to re-evaluate deferred/due tasks asynchronously
  /// (e.g. when a previously busy `ChatSession` finishes its turn).
  ///
  /// Always schedules via [_arm(immediate: true)] rather than calling
  /// [processDueTasks] inline so a `ChangeNotifier` listener fired during a
  /// synchronous `KernelEventSource.emit(TurnEnded)` stack can never re-enter
  /// `session.send()` on the same `sync: true` event stream.
  void wakeSoon() {
    if (_disposed || _dispatcher == null) return;
    final now = _localNow();
    for (final id in List.of(_deferredRetryAt.keys)) {
      _deferredRetryAt[id] = now;
    }
    for (final id in List.of(_pendingManualRuns.keys)) {
      _pendingManualRuns[id] = now;
    }
    if (_tickRunning) {
      _recheckRequested = true;
      return;
    }
    _arm(immediate: true);
  }

  /// Checks all enabled tasks and pending manual retries and dispatches any
  /// that are due by now.
  ///
  /// Exposed for deterministic clock-driven testing in addition to internal
  /// timer triggers.
  Future<void> processDueTasks() async {
    if (_disposed) return;
    if (_tickRunning) {
      _recheckRequested = true;
      return;
    }
    final dispatcher = _dispatcher;
    if (dispatcher == null) return;

    _tickRunning = true;
    _timer?.cancel();
    _timer = null;

    var changed = false;
    final settledRuns = <(ScheduledTask, ScheduleDispatchResult)>[];
    try {
      final now = _localNow();
      final due = <({String id, DateTime dueAt, bool isManual})>[];
      final queuedIds = <String>{};

      for (final MapEntry(key: id, value: retryAt) in List.of(
        _pendingManualRuns.entries,
      )) {
        final task = _tasks[id];
        if (task == null) {
          _pendingManualRuns.remove(id);
          continue;
        }
        if (_inFlight.contains(id)) continue;
        if (!retryAt.isAfter(now)) {
          due.add((id: id, dueAt: retryAt, isManual: true));
          queuedIds.add(id);
        }
      }

      for (final task in _tasks.values) {
        if (queuedIds.contains(task.id)) continue;
        if (!task.enabled || task.nextRunAt == null) continue;
        if (_inFlight.contains(task.id)) continue;
        final retryAt = _deferredRetryAt[task.id];
        final effectiveDue = retryAt != null && retryAt.isAfter(task.nextRunAt!)
            ? retryAt
            : task.nextRunAt!;
        if (!effectiveDue.isAfter(now)) {
          due.add((id: task.id, dueAt: effectiveDue, isManual: false));
        }
      }
      due.sort((a, b) => a.dueAt.compareTo(b.dueAt));

      for (final entry in due) {
        if (_disposed) break;
        final current = _tasks[entry.id];
        if (current == null) continue;
        if (entry.isManual) {
          if (!_pendingManualRuns.containsKey(current.id)) continue;
        } else if (!current.enabled) {
          continue;
        }
        // Guard against concurrent runTaskNow() launching while an earlier
        // entry in this batch was awaiting its dispatcher.
        if (_inFlight.contains(current.id)) continue;

        final dispatchRevision = _revisionOf(current.id);
        _inFlight.add(current.id);
        ScheduleDispatchResult result;
        try {
          result = await dispatcher(current, formatDispatchPrompt(current));
        } on Object catch (error) {
          result = (outcome: ScheduleDispatchOutcome.failed, error: '$error');
        } finally {
          _inFlight.remove(current.id);
        }
        if (_disposed) break;

        // Re-read in case the task was deleted, paused, or rescheduled while
        // dispatching so stale outcomes never overwrite or disable a new spec.
        final latest = _tasks[entry.id];
        if (latest == null || _revisionOf(latest.id) != dispatchRevision) {
          continue;
        }

        final finishedAt = _localNow();
        if (entry.isManual) {
          if (_applyManualDispatchOutcome(latest, result, finishedAt)) {
            changed = true;
          }
          if (result.outcome != ScheduleDispatchOutcome.deferredBusy) {
            settledRuns.add((_tasks[latest.id] ?? latest, result));
          }
          continue;
        }

        if (!latest.enabled) continue;

        switch (result.outcome) {
          case ScheduleDispatchOutcome.delivered:
            _deferredRetryAt.remove(latest.id);
            final nextCount = latest.runCount + 1;
            final cap = latest.effectiveMaxRuns;
            final reachedCap = cap != null && nextCount >= cap;
            DateTime? nextRun;
            var stillEnabled = !reachedCap;
            String? nextError;
            if (stillEnabled) {
              if (latest.kind == ScheduleKind.cron) {
                nextRun = latest.spec.computeNextRun(finishedAt);
                if (nextRun == null) {
                  stillEnabled = false;
                  nextError =
                      'Cron expression "${latest.cron}" has no upcoming match.';
                }
              } else {
                // One-shot completed.
                stillEnabled = false;
                nextRun = null;
              }
            }
            _tasks[latest.id] = latest.copyWith(
              runCount: nextCount,
              lastRunAt: finishedAt,
              nextRunAt: nextRun,
              enabled: stillEnabled,
              lastError: nextError,
            );
            changed = true;
            settledRuns.add((_tasks[latest.id]!, result));

          case ScheduleDispatchOutcome.deferredBusy:
            _deferredRetryAt[latest.id] = finishedAt.add(busyRetryDelay);

          case ScheduleDispatchOutcome.failed:
            _deferredRetryAt.remove(latest.id);
            final message =
                _nonEmptyTrimmed(result.error) ?? 'Failed to deliver task.';
            if (latest.kind == ScheduleKind.cron) {
              final nextRun = latest.spec.computeNextRun(finishedAt);
              _tasks[latest.id] = latest.copyWith(
                lastError: message,
                nextRunAt: nextRun,
                enabled: nextRun != null,
              );
            } else {
              _tasks[latest.id] = latest.copyWith(
                lastError: message,
                nextRunAt: null,
                enabled: false,
              );
            }
            changed = true;
            settledRuns.add((_tasks[latest.id]!, result));
        }
      }
    } finally {
      _tickRunning = false;
    }

    if (changed && !_disposed) {
      await _persist();
      _notify();
    }

    if (!_disposed) {
      for (final (task, result) in settledRuns) {
        _emitRun(task, result);
      }
    }

    if (!_disposed) {
      if (_recheckRequested) {
        _recheckRequested = false;
        _arm(immediate: true);
      } else {
        _arm();
      }
    }
  }

  /// Waits for all queued persistence writes to complete.
  Future<void> flush() => _persistChain;

  ScheduledTask _requireTask(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      throw const ScheduleException(
        'Missing task ID. Run "baocode-schedule list --all" to see task IDs.',
      );
    }
    final task = _tasks[trimmed];
    if (task == null) {
      throw ScheduleException(
        'Scheduled task "$trimmed" not found. Run "baocode-schedule list --all" '
        'to see existing task IDs.',
        statusCode: 404,
      );
    }
    return task;
  }

  String _generateId() {
    for (var attempt = 0; attempt < 32; attempt++) {
      final buf = StringBuffer('sch_');
      for (var i = 0; i < 8; i++) {
        buf.write(_random.nextInt(16).toRadixString(16));
      }
      final candidate = buf.toString();
      if (!_tasks.containsKey(candidate)) return candidate;
    }
    return 'sch_${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
  }

  static String _sanitizeName(String? rawName, String prompt) {
    final cleaned = rawName?.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
    if (cleaned == null || cleaned.isEmpty) {
      return ScheduledTask.deriveName(prompt);
    }
    if (cleaned.length <= ScheduledTask.maxNameLength) return cleaned;
    return '${cleaned.substring(0, ScheduledTask.maxNameLength - 1).trimRight()}…';
  }

  static String? _nonEmptyTrimmed(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static final _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

  static String? _validateModelOptionArg(Object? raw, String flagName) {
    if (raw == null) return null;
    if (raw is! String) {
      throw ScheduleException('Invalid $flagName value: expected a string.');
    }
    return _validateModelOption(raw, flagName);
  }

  static String? _validateModelOption(String? raw, String flagName) {
    if (raw == null) return null;
    if (_controlCharPattern.hasMatch(raw)) {
      throw ScheduleException(
        'Invalid $flagName value: control characters are not allowed.',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length > ScheduledTask.maxModelOptionLength) {
      throw ScheduleException(
        'Invalid $flagName value: length ${trimmed.length} exceeds maximum '
        '${ScheduledTask.maxModelOptionLength} characters.',
      );
    }
    return trimmed;
  }

  int _revisionOf(String id) => _taskRevisions[id] ?? 0;

  void _bumpRevision(String id) {
    _taskRevisions[id] = _revisionOf(id) + 1;
  }

  DateTime _localNow() {
    final now = _clock();
    return now.isUtc ? now.toLocal() : now;
  }

  void _arm({bool immediate = false}) {
    _timer?.cancel();
    _timer = null;
    if (_disposed || _tickRunning || _dispatcher == null) return;

    if (immediate) {
      _timer = Timer(Duration.zero, () => unawaited(processDueTasks()));
      return;
    }

    DateTime? earliest;
    for (final MapEntry(key: id, value: retryAt)
        in _pendingManualRuns.entries) {
      if (!_tasks.containsKey(id) || _inFlight.contains(id)) continue;
      if (earliest == null || retryAt.isBefore(earliest)) {
        earliest = retryAt;
      }
    }
    for (final task in _tasks.values) {
      if (!task.enabled || task.nextRunAt == null) continue;
      if (_inFlight.contains(task.id)) continue;
      final retryAt = _deferredRetryAt[task.id];
      final effective = retryAt != null && retryAt.isAfter(task.nextRunAt!)
          ? retryAt
          : task.nextRunAt!;
      if (earliest == null || effective.isBefore(earliest)) {
        earliest = effective;
      }
    }
    if (earliest == null) return;

    final wait = earliest.difference(_localNow());
    final delay = wait <= Duration.zero
        ? Duration.zero
        : wait < maxTimerSlice
        ? wait
        : maxTimerSlice;
    _timer = Timer(delay, () => unawaited(processDueTasks()));
  }

  Future<void> _persist() {
    final snapshot = List<ScheduledTask>.unmodifiable(_tasks.values);
    final next = _persistChain.then((_) async {
      try {
        await _store.save(snapshot);
      } on Object catch (error) {
        debugPrint('Failed to persist scheduled tasks: $error');
      }
    });
    _persistChain = next;
    return next;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _runListeners.clear();
    super.dispose();
  }
}
