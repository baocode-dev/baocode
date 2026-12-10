/// Pure presentation helpers for the Antigravity Swarm pane.
///
/// These functions only read an immutable [SwarmSnapshot] (through its plan and
/// board messages) and never infer success from a worker being killed, stopped
/// or otherwise dormant. No Flutter/UI imports live here, so the same rules can
/// be used by the pane, the graph view, and tests.
library;

import '../swarm/swarm_model.dart';

/// The outcome of a worker's current assignment.
enum SwarmThreadOutcome {
  /// The worker has an assignment and no later `[done]` / `[stall]` post.
  pending,

  /// The worker's own `[done]` post was seen after the assignment.
  done,

  /// The worker's own `[stall]` post was seen after the assignment.
  stalled,
}

/// One worker assignment from the real `plan.json` schema, with the board
/// evidence that followed it.
class SwarmThreadAssignment {
  const SwarmThreadAssignment({
    required this.worker,
    required this.threadId,
    required this.threadTitle,
    required this.task,
    required this.assignedSeq,
    required this.doneSeq,
    required this.stallSeq,
  });

  /// The worker name: the key of `plan.tasks` / an entry of `threads.tasks`.
  final String worker;

  /// `plan.json` thread id (empty when the worker is not in a thread).
  final String threadId;

  /// `plan.json` thread title (empty when the worker is not in a thread).
  final String threadTitle;

  /// The task description from `plan.tasks` (the map value).
  final String task;

  /// Board sequence of the latest assignment/brief post for this worker, or 0
  /// if the worker was only present in plan.json.
  final int assignedSeq;

  /// Sequence of the worker's own `[done]` post after [assignedSeq], or null.
  final int? doneSeq;

  /// Sequence of the worker's own `[stall]` post after [assignedSeq], or null.
  final int? stallSeq;

  /// Whether the task has credible completion evidence.
  ///
  /// A killed or dormant worker never counts as success: only the worker's own
  /// `[done]` post after the latest assignment does.
  bool get isDone => outcome == SwarmThreadOutcome.done;

  /// The board-derived outcome, falling back to pending for unknown evidence.
  SwarmThreadOutcome get outcome {
    final done = doneSeq;
    final stall = stallSeq;
    if (done == null && stall == null) return SwarmThreadOutcome.pending;
    if (done == null || (stall != null && stall > done)) {
      return SwarmThreadOutcome.stalled;
    }
    return SwarmThreadOutcome.done;
  }
}

/// A plan thread grouped with its worker assignments.
class SwarmThreadGroup {
  const SwarmThreadGroup({
    required this.id,
    required this.title,
    required this.goal,
    required this.assignments,
    required this.unassignedTasks,
  });

  final String id;
  final String title;
  final String? goal;

  /// Workers in this thread, each with their board-derived outcome.
  final List<SwarmThreadAssignment> assignments;

  /// Workers in `plan.tasks` with no thread in `plan.json`.
  final List<String> unassignedTasks;

  bool get isEmpty => assignments.isEmpty && unassignedTasks.isEmpty;

  int get doneCount => assignments.where((a) => a.isDone).length;

  int get totalCount => assignments.length + unassignedTasks.length;
}

/// The result of assessing task completion from board + plan evidence.
class SwarmTaskCompletion {
  const SwarmTaskCompletion({
    required this.total,
    required this.done,
    required this.groups,
    required this.assignments,
    required this.unassignedTasks,
    required this.headSeq,
  });

  /// Number of distinct workers/tasks found in plan.json.
  final int total;

  /// Number of workers with credible completion evidence.
  final int done;

  /// Threads in plan order, each with its worker assignments.
  final List<SwarmThreadGroup> groups;

  /// All worker assignments, in plan order.
  final List<SwarmThreadAssignment> assignments;

  /// Workers from `plan.tasks` with no thread.
  final List<String> unassignedTasks;

  /// Highest board sequence observed (for optional callers limiting replay).
  final int headSeq;

  /// Fraction of workers with credible completion evidence, 0..1.
  double get progress => total == 0 ? 0 : done / total;

  bool get isComplete => total > 0 && done >= total;
}

final RegExp _leadingMentions = RegExp(r'^\s*((?:@[A-Za-z0-9_-]+\s+)+)');
final RegExp _mentionPattern = RegExp(r'@([A-Za-z0-9_-]+)');

String _normalize(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Returns the worker names explicitly addressed at the very start of a post.
///
/// A native launch brief assigns its leading recipient(s). Ordinary posts
/// reopen work only when the coordinator or the worker's reported parent
/// addresses it directly. This deliberately treats a direct follow-up as
/// pending until the worker reports again; it does not guess at prose intent.
/// Mentions in the body and broadcasts do not reset unrelated tasks.
Set<String> _assignedWorkers(
  SwarmMessage message,
  Set<String> workers,
  Map<String, String> aliases,
  Map<String, SwarmMember> roster,
) {
  if (message.isDone || message.isStall) return const <String>{};
  final prefix = _leadingMentions.firstMatch('${message.text.trim()} ');
  if (prefix == null) return const <String>{};
  final sender = _normalize(message.agent);
  if (roster[sender]?.role.isAuxiliary ?? false) return const <String>{};
  final assigned = <String>{};
  for (final match in _mentionPattern.allMatches(prefix.group(1)!)) {
    final name = _normalize(match.group(1)!);
    if (name == 'all') continue;
    final direct = aliases[name];
    final recipients = direct == null
        ? workers.where(
            (worker) =>
                RegExp('^${RegExp.escape(name)}-\\d+\$')
                    .hasMatch(_normalize(worker)),
          )
        : [direct];
    for (final worker in recipients) {
      final parent = roster[_normalize(worker)]?.parent;
      if (message.isBrief ||
          sender == 'coordinator' ||
          roster[sender]?.role == SwarmMemberRole.coordinator ||
          (parent != null && _normalize(parent) == sender)) {
        assigned.add(worker);
      }
    }
  }
  return assigned;
}

/// Computes task completion from plan.json and the board's own posts.
///
/// The real schema is `plan.tasks = {workerName: taskDescription}` and
/// `plan.threads[].tasks = [workerName, ...]`. Native launches are `kind:
/// 'brief'` posts mentioning the worker. Only that worker's own `[done]` /
/// `[stall]` prefix post counts as completion; a `[done]` quoted in prose,
/// an auxiliary member's report, or another worker's report never does.
/// Killed, stopped or dormant workers are never counted as success. [maxSeq],
/// when supplied, restricts evidence to posts up to that sequence.
SwarmTaskCompletion computeSwarmTaskCompletion(
  SwarmSnapshot snapshot, {
  int? maxSeq,
}) {
  final plan = snapshot.plan;
  final tasks = <String, String>{};
  final threadWorkers = <String, List<String>>{};
  final threadTitles = <String, String>{};
  final threadGoals = <String, String?>{};
  final threadOrder = <String>[];

  // Only real roster workers with a task-bearing role count. A worker may be
  // claimed by only one thread (first wins), so totals never double-count.
  final roster = {
    for (final member in snapshot.members) _normalize(member.name): member,
  };
  final byRole = <String, SwarmMember>{};
  for (final member in snapshot.members) {
    if (member.role.isAuxiliary || member.role == SwarmMemberRole.coordinator) {
      continue;
    }
    final key = _normalize(member.name);
    if (key.isNotEmpty) byRole.putIfAbsent(key, () => member);
  }
  final claimed = <String>{};

  if (plan != null) {
    for (final entry in plan.tasks.entries) {
      final worker = entry.key.trim();
      if (worker.isEmpty) continue;
      final member = byRole[_normalize(worker)];
      if (member == null) continue;
      tasks[member.name] = entry.value;
    }
    for (final thread in plan.threads) {
      if (!threadOrder.contains(thread.id)) threadOrder.add(thread.id);
      threadTitles[thread.id] = thread.title;
      threadGoals[thread.id] = thread.goal;
      final list = threadWorkers.putIfAbsent(thread.id, () => <String>[]);
      for (final raw in thread.tasks) {
        final worker = raw.trim();
        if (worker.isEmpty) continue;
        final member = byRole[_normalize(worker)];
        if (member == null || !claimed.add(member.name)) continue;
        list.add(member.name);
        tasks.putIfAbsent(member.name, () => '');
      }
    }
  } else {
    // No plan: use the real roster so the UI is not stuck at 0/0.
    for (final member in byRole.values) {
      tasks[member.name] = '';
    }
  }

  // Match mentions case-insensitively to real worker names.
  final aliases = <String, String>{
    for (final worker in tasks.keys) _normalize(worker): worker,
  };
  final workers = tasks.keys.toSet();

  final limit = maxSeq;
  final messages =
      snapshot.messages.where((m) => limit == null || m.seq <= limit).toList()
        ..sort((a, b) => a.seq.compareTo(b.seq));

  final headSeq = messages.isEmpty ? 0 : messages.last.seq;

  // The latest assignment for a worker is its current one. Launch briefs and
  // conservative direct leading-mention requests (coordinator/parent ordinary
  // posts) restart it as pending.
  final assignedSeq = <String, int>{};
  for (final message in messages) {
    for (final worker in _assignedWorkers(message, workers, aliases, roster)) {
      assignedSeq[worker] = message.seq;
    }
  }

  // Only the worker's own outcome-prefix post counts. Quoted `[done]`,
  // coordinator/narrator reports, and other workers' posts are ignored.
  final doneSeq = <String, int>{};
  final stallSeq = <String, int>{};
  for (final message in messages) {
    final worker = aliases[_normalize(message.agent)];
    if (worker == null || !workers.contains(worker)) continue;
    final start = assignedSeq[worker] ?? 0;
    if (message.seq <= start) continue;
    if (message.isDone) {
      doneSeq[worker] = message.seq;
    } else if (message.isStall) {
      stallSeq[worker] = message.seq;
    }
  }

  SwarmThreadAssignment makeAssignment(
    String worker,
    String threadId,
    String title,
  ) {
    final start = assignedSeq[worker] ?? 0;
    final done = doneSeq[worker];
    final stall = stallSeq[worker];
    return SwarmThreadAssignment(
      worker: worker,
      threadId: threadId,
      threadTitle: title,
      task: tasks[worker] ?? '',
      assignedSeq: start,
      doneSeq: done != null && done > start ? done : null,
      stallSeq: stall != null && stall > start ? stall : null,
    );
  }

  final assignments = <SwarmThreadAssignment>[];
  final groups = <SwarmThreadGroup>[];
  for (final id in threadOrder) {
    final workers = threadWorkers[id] ?? const <String>[];
    final groupAssignments = <SwarmThreadAssignment>[
      for (final worker in workers)
        makeAssignment(worker, id, threadTitles[id] ?? ''),
    ];
    assignments.addAll(groupAssignments);
    groups.add(
      SwarmThreadGroup(
        id: id,
        title: threadTitles[id] ?? id,
        goal: threadGoals[id],
        assignments: groupAssignments,
        unassignedTasks: const <String>[],
      ),
    );
  }

  // Workers not claimed by a plan thread go to a synthetic "Other" group;
  // the pane supplies the localized title. This keeps one assignment per
  // worker and avoids done > total.
  final unassignedWorkers = <String>[];
  final otherAssignments = <SwarmThreadAssignment>[];
  for (final worker in tasks.keys) {
    if (threadWorkers.values.any((list) => list.contains(worker))) continue;
    otherAssignments.add(makeAssignment(worker, '', ''));
    unassignedWorkers.add(worker);
  }
  if (otherAssignments.isNotEmpty) {
    assignments.addAll(otherAssignments);
    groups.add(
      SwarmThreadGroup(
        id: '',
        title: '',
        goal: null,
        assignments: otherAssignments,
        unassignedTasks: const <String>[],
      ),
    );
  }

  final allDone = assignments.where((a) => a.isDone).length;

  return SwarmTaskCompletion(
    total: tasks.length,
    done: allDone,
    groups: groups,
    assignments: assignments,
    unassignedTasks: unassignedWorkers,
    headSeq: headSeq,
  );
}

/// Groups board posts by their own outcome prefix, newest first.
///
/// The narration is not required: only actual `[done]` / `[stall]` prefixes are
/// grouped, and everything else stays in [SwarmOutcomeGroups.pending].
class SwarmOutcomeGroups {
  const SwarmOutcomeGroups({
    required this.done,
    required this.stalled,
    required this.pending,
  });

  final List<SwarmMessage> done;
  final List<SwarmMessage> stalled;
  final List<SwarmMessage> pending;
}

SwarmOutcomeGroups groupSwarmMessagesByOutcome(
  Iterable<SwarmMessage> messages, {
  int? maxSeq,
}) {
  final done = <SwarmMessage>[];
  final stalled = <SwarmMessage>[];
  final pending = <SwarmMessage>[];
  final limit = maxSeq;
  final visible = messages.where((m) => limit == null || m.seq <= limit);
  for (final message in visible) {
    if (message.isDone) {
      done.add(message);
    } else if (message.isStall) {
      stalled.add(message);
    } else {
      pending.add(message);
    }
  }
  for (final list in [done, stalled, pending]) {
    list.sort((a, b) => b.seq.compareTo(a.seq));
  }
  return SwarmOutcomeGroups(done: done, stalled: stalled, pending: pending);
}
