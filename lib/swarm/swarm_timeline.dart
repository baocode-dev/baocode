/// Indexed, immutable board projection for the Antigravity Swarm pane.
///
/// The raw board is an append-only log of [SwarmMessage] posts. Re-deriving
/// completion state, visible membership, edges and "waiting for" by scanning
/// and sorting the whole log on every UI getter is quadratic over a replay.
/// [SwarmTimeline] ingests messages once (sequentially), keeps per-member
/// histories and per-edge prefix counts, and answers any frame at a board
/// sequence with a binary search plus O(1)/O(log n) lookups.
///
/// This is a pure Dart module: no Flutter/UI imports. Completion semantics are
/// deliberately identical to `computeSwarmTaskCompletion` in
/// `swarm_presentation.dart`, but computed once per snapshot instead of once
/// per getter/frame.
library;

import 'package:bao_remote/acp.dart'
    show
        RosterMentionIndex,
        SwarmEdge,
        SwarmMember,
        SwarmMemberRole,
        SwarmMemberStatus,
        SwarmMessage,
        SwarmPlan,
        SwarmSnapshot;

import 'swarm_presentation.dart'
    show SwarmTaskCompletion, SwarmThreadAssignment, SwarmThreadGroup;

/// One immutable projection of the board at sequence [seq].
class SwarmFrame {
  const SwarmFrame({
    required this.seq,
    required this.message,
    required this.completion,
    required this.members,
    required this.edges,
    required this.latestPosts,
    required this.visibleNames,
    required this.waitingFor,
  });

  /// Board sequence this frame describes. 0 is the empty board.
  final int seq;

  /// The last post with seq <= [seq], or null for an empty board.
  final SwarmMessage? message;

  /// Plan-derived task completion using only evidence up to [seq].
  final SwarmTaskCompletion completion;

  /// Members visible at [seq]: first-seen identities in historical frames,
  /// the full roster at the live head.
  final List<SwarmMember> members;

  /// Directed mention edges accumulated through [seq].
  final List<SwarmEdge> edges;

  /// Latest post by each visible member, up to [seq] (including reports).
  final Map<String, SwarmMessage> latestPosts;

  /// Normalized names of members visible at [seq].
  final Set<String> visibleNames;

  /// Latest outgoing mention targets per member that have not yet reported
  /// back after that outgoing post. Only safe routing signals are included.
  final Map<String, List<String>> waitingFor;
}

/// A single ingestible board post with its precalculated routing facts.
class _IndexedMessage {
  const _IndexedMessage({
    required this.message,
    required this.direct,
    required this.viaAll,
    required this.introduces,
    required this.isReport,
  });

  final SwarmMessage message;
  final List<(String from, String to)> direct;
  final List<(String from, String to)> viaAll;

  /// Primary members first observed through this post.
  final List<SwarmMember> introduces;

  /// True for the sender's own outcome-prefix (`[done]` / `[stall]`) post.
  final bool isReport;
}

String _normalize(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Incremental index over an immutable [SwarmSnapshot] board.
///
/// Construction walks the log once. [update] reuses the already-parsed prefix
/// when new snapshots append the same [SwarmMessage] objects; a non-append
/// change resets and rebuilds the index. Frames are immutable snapshots and up
/// to 24 are cached in a bounded LRU.
class SwarmTimeline {
  SwarmTimeline(SwarmSnapshot snapshot) : _snapshot = snapshot {
    _rebuild();
  }

  static const int maxCachedFrames = 24;

  SwarmSnapshot _snapshot;
  late List<SwarmMessage> _messages;
  late List<int> _seqs;
  late List<_IndexedMessage> _indexed;
  late List<SwarmMember> _roster;
  late Map<String, SwarmMember> _rosterByLower;

  /// Non-auxiliary members including coordinator, for edge routing only.
  late Map<String, SwarmMember> _primaryByLower;

  /// The coordinator member, or a synthetic default if absent.
  late SwarmMember _coordinator;

  /// Structural signatures used to detect real changes across snapshots.
  /// Per-message hashes avoid delimiter collisions and allow O(n) prefix
  /// comparison without building a full serialized board string.
  late List<int> _messageHashes;
  late int _planSignature;
  late int _rosterShapeSignature;
  late RosterMentionIndex _mentionIndex;
  late Map<String, List<(int seq, int index)>> _assignments;
  late Map<String, List<(int seq, int index)>> _done;
  late Map<String, List<(int seq, int index)>> _stall;
  late Map<String, List<(int seq, int index)>> _posts;
  late Map<String, int> _firstIndexByLower;

  /// First-seen index for all primary members including coordinator.
  late Map<String, int> _firstPrimaryIndexByLower;
  late Map<String, String> _canonicalByLower;
  late Map<(String from, String to), List<int>> _directAt;
  late Map<(String from, String to), List<int>> _viaAllAt;
  late List<(String from, String to)> _edgeKeys;
  late Map<(String from, String to), int> _edgeKeyIndex;
  late Map<int, Set<String>> _channelMembers;

  /// Visible primary member names accumulated during sequential ingest.
  final Set<String> _visibleDuringIngest = <String>{};

  /// Plan structure computed once from the snapshot.
  late Map<String, String> _planTasks;
  late Map<String, List<String>> _planThreadWorkers;
  late Map<String, String> _planThreadTitles;
  late Map<String, String?> _planThreadGoals;
  late List<String> _planThreadOrder;
  late Set<String> _planClaimedWorkers;

  /// Total number of posts ever parsed by [_ingest] (diagnostic).
  int _processedMessages = 0;

  /// Posts parsed since the last [resetProcessedMessages] call.
  int _processedSinceReset = 0;

  final Map<int, SwarmFrame> _frameCache = <int, SwarmFrame>{};

  /// Most-recently-used first; bounded to [maxCachedFrames].
  final List<int> _cacheOrder = <int>[];

  /// The snapshot this index was built from.
  SwarmSnapshot get snapshot => _snapshot;

  /// Number of indexed posts (the full board length).
  int get indexedMessages => _messages.length;

  /// Number of posts actually parsed into the index.
  ///
  /// Incremental appends only parse new posts, so this stays below
  /// [indexedMessages] across repeated [update] calls; a full rebuild makes
  /// them equal.
  int get processedMessages => _processedMessages;

  /// Posts parsed since the last [resetProcessedMessages] call.
  ///
  /// Use this in benchmarks to prove that an append after a serialized
  /// round-trip only ingests the new tail, not the whole board.
  int get processedSinceReset => _processedSinceReset;

  /// Resets [processedSinceReset] to zero without changing the index.
  void resetProcessedMessages() {
    _processedSinceReset = 0;
  }

  /// Index of the last message with `seq <= [seq]`, or -1.
  int indexAtOrBefore(int seq) {
    var low = 0;
    var high = _seqs.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = low + ((high - low) >> 1);
      if (_seqs[mid] <= seq) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  /// Replaces the underlying snapshot.
  ///
  /// Native ACP round-trips recreate message objects on every report, so
  /// identity comparison is useless. Instead we compare stable field-level
  /// signatures of the prefix, plan and roster shape. If only the tail grew,
  /// just the new posts are ingested. Metadata-only changes (status, model,
  /// activity) refresh the roster and frame cache without re-parsing history.
  void update(SwarmSnapshot snapshot) {
    if (identical(snapshot, _snapshot)) return;
    final newMessages = snapshot.messages;
    final newHashes = _messageHashesFor(newMessages);
    final newPlanSig = _calcPlanSignature(snapshot.plan);
    final newRosterShapeSig = _calcRosterShapeSignature(snapshot.members);

    final planChanged = newPlanSig != _planSignature;
    final rosterShapeChanged = newRosterShapeSig != _rosterShapeSignature;
    final swarmChanged = snapshot.swarmId != _snapshot.swarmId;
    var prefixUnchanged = !swarmChanged;
    if (prefixUnchanged && newHashes.length >= _messageHashes.length) {
      for (var i = 0; i < _messageHashes.length; i++) {
        if (newHashes[i] != _messageHashes[i]) {
          prefixUnchanged = false;
          break;
        }
      }
    } else if (prefixUnchanged && newHashes.length < _messageHashes.length) {
      prefixUnchanged = false;
    }
    final appended = newMessages.length > _messages.length;

    if (prefixUnchanged && !planChanged && !rosterShapeChanged) {
      _messageHashes = newHashes;
      if (appended) {
        _append(newMessages, snapshot);
      } else {
        // No new posts: refresh roster/status, invalidate frames only.
        _refreshMetadata(snapshot);
      }
      return;
    }

    // Real structural change: rebuild everything.
    _snapshot = snapshot;
    _rebuild();
  }

  /// Refreshes the snapshot and derived member lookups without re-ingesting.
  void _refreshMetadata(SwarmSnapshot snapshot) {
    _snapshot = snapshot;
    _messages = snapshot.messages;
    _roster = [
      for (final m in snapshot.members)
        if (!m.role.isAuxiliary && m.role != SwarmMemberRole.coordinator) m,
    ];
    _rosterByLower = {
      for (final member in _roster) _normalize(member.name): member,
    };
    _primaryByLower = {
      for (final member in snapshot.members)
        if (!member.role.isAuxiliary) _normalize(member.name): member,
    };
    _coordinator = snapshot.members.firstWhere(
      (m) => m.role == SwarmMemberRole.coordinator,
      orElse: () => const SwarmMember(
        name: 'coordinator',
        conversationId: '',
        role: SwarmMemberRole.coordinator,
        status: SwarmMemberStatus.working,
      ),
    );
    _clearCache();
  }

  static List<int> _messageHashesFor(List<SwarmMessage> messages) => [
    for (final m in messages)
      Object.hash(
        m.seq,
        m.agent,
        m.text,
        m.kind,
        m.time,
        m.channel,
        Object.hashAll(m.mentions),
        Object.hashAll(m.channelMentions),
        m.isAll,
      ),
  ];

  static int _calcPlanSignature(SwarmPlan? plan) {
    if (plan == null) return 0;
    // Insertion order matters; sort keys so map iteration differences don't
    // trigger false rebuilds.
    final taskKeys = plan.tasks.keys.toList()..sort();
    final taskHash = Object.hashAll([
      for (final key in taskKeys) Object.hash(key, plan.tasks[key]),
    ]);
    final threadHash = Object.hashAll([
      for (final thread in plan.threads)
        Object.hash(
          thread.id,
          thread.title,
          thread.goal,
          Object.hashAll(thread.tasks),
        ),
    ]);
    return Object.hash(plan.goalTitle, plan.goalLine, taskHash, threadHash);
  }

  /// Shape = identity + hierarchy + channels + role, not volatile status.
  static int _calcRosterShapeSignature(List<SwarmMember> members) =>
      Object.hashAll([
        for (final m in members)
          Object.hash(m.name, m.role, m.parent, Object.hashAll(m.channels)),
      ]);

  void _append(List<SwarmMessage> newMessages, SwarmSnapshot snapshot) {
    final start = _messages.length;
    for (var i = start; i < newMessages.length; i++) {
      _ingest(newMessages[i], i);
      _seqs.add(newMessages[i].seq);
    }
    _messages = newMessages;
    _snapshot = snapshot;
    _clearCache();
  }

  void _clearCache() {
    _frameCache.clear();
    _cacheOrder.clear();
  }

  void _rebuild() {
    _messages = _snapshot.messages;
    _messageHashes = _messageHashesFor(_messages);
    _planSignature = _calcPlanSignature(_snapshot.plan);
    _rosterShapeSignature = _calcRosterShapeSignature(_snapshot.members);
    _seqs = [for (final m in _messages) m.seq];
    _roster = [
      for (final m in _snapshot.members)
        if (!m.role.isAuxiliary && m.role != SwarmMemberRole.coordinator) m,
    ];
    _rosterByLower = {
      for (final member in _roster) _normalize(member.name): member,
    };
    _primaryByLower = {
      for (final member in _snapshot.members)
        if (!member.role.isAuxiliary) _normalize(member.name): member,
    };
    _coordinator = _snapshot.members.firstWhere(
      (m) => m.role == SwarmMemberRole.coordinator,
      orElse: () => const SwarmMember(
        name: 'coordinator',
        conversationId: '',
        role: SwarmMemberRole.coordinator,
        status: SwarmMemberStatus.working,
      ),
    );
    _mentionIndex = RosterMentionIndex({
      for (final member in _snapshot.members)
        if (!member.role.isAuxiliary) member.name,
    });
    _assignments = <String, List<(int seq, int index)>>{};
    _done = <String, List<(int seq, int index)>>{};
    _stall = <String, List<(int seq, int index)>>{};
    _posts = <String, List<(int seq, int index)>>{};
    _firstIndexByLower = <String, int>{};
    _firstPrimaryIndexByLower = <String, int>{};
    _canonicalByLower = <String, String>{};
    _directAt = <(String from, String to), List<int>>{};
    _viaAllAt = <(String from, String to), List<int>>{};
    _edgeKeys = <(String from, String to)>[];
    _edgeKeyIndex = <(String from, String to), int>{};
    _channelMembers = <int, Set<String>>{};
    _visibleDuringIngest.clear();
    _buildPlanStructure();
    _indexed = <_IndexedMessage>[];
    _processedMessages = 0;
    for (var i = 0; i < _messages.length; i++) {
      _ingest(_messages[i], i);
    }
    _clearCache();
  }

  void _buildPlanStructure() {
    _planTasks = <String, String>{};
    _planThreadWorkers = <String, List<String>>{};
    _planThreadTitles = <String, String>{};
    _planThreadGoals = <String, String?>{};
    _planThreadOrder = <String>[];
    _planClaimedWorkers = <String>{};
    final plan = _snapshot.plan;
    if (plan != null) {
      for (final entry in plan.tasks.entries) {
        final worker = entry.key.trim();
        if (worker.isEmpty) continue;
        final member = _rosterByLower[_normalize(worker)];
        if (member == null) continue;
        _planTasks[member.name] = entry.value;
      }
      for (final thread in plan.threads) {
        if (!_planThreadOrder.contains(thread.id)) {
          _planThreadOrder.add(thread.id);
        }
        _planThreadTitles[thread.id] = thread.title;
        _planThreadGoals[thread.id] = thread.goal;
        final list = _planThreadWorkers.putIfAbsent(
          thread.id,
          () => <String>[],
        );
        for (final raw in thread.tasks) {
          final worker = raw.trim();
          if (worker.isEmpty) continue;
          final member = _rosterByLower[_normalize(worker)];
          if (member == null || !_planClaimedWorkers.add(member.name)) continue;
          list.add(member.name);
          _planTasks.putIfAbsent(member.name, () => '');
        }
      }
    } else {
      for (final member in _roster) {
        _planTasks[member.name] = '';
      }
    }
  }

  void _recordEvent(
    Map<String, List<(int seq, int index)>> map,
    String key,
    int seq,
    int index,
  ) {
    map.putIfAbsent(key, () => <(int seq, int index)>[]).add((seq, index));
  }

  void _recordEdge(
    Map<(String from, String to), List<int>> map,
    (String from, String to) key,
    int index,
  ) {
    map.putIfAbsent(key, () => <int>[]).add(index);
    if (!_edgeKeyIndex.containsKey(key)) {
      _edgeKeyIndex[key] = _edgeKeys.length;
      _edgeKeys.add(key);
    }
  }

  void _ingest(SwarmMessage message, int index) {
    final agentLower = _normalize(message.agent);
    final sender = _primaryByLower[agentLower];
    final worker = _rosterByLower[agentLower];
    final introduces = <SwarmMember>[];
    if (worker != null) {
      _canonicalByLower.putIfAbsent(agentLower, () => worker.name);
      if (!_firstIndexByLower.containsKey(agentLower)) {
        _firstIndexByLower[agentLower] = index;
        introduces.add(worker);
      }
    }
    if (sender != null) {
      _visibleDuringIngest.add(sender.name);
      _firstPrimaryIndexByLower.putIfAbsent(agentLower, () => index);
    }

    final parsed = _mentionIndex.parse(message.text);
    final isAll = message.isAll || parsed.isAll;
    final directTargets = <String>{};
    final mentionTargets = <String>[...message.mentions, ...parsed.mentions];
    final direct = <(String from, String to)>[];
    final viaAll = <(String from, String to)>[];

    if (sender != null) {
      for (final token in mentionTargets) {
        final lower = _normalize(token);
        final target =
            _primaryByLower[lower] ?? _primaryByLower[token.toLowerCase()];
        if (target == null || target.name == sender.name) continue;
        if (!directTargets.add(target.name)) continue;
        _visibleDuringIngest.add(target.name);
        _firstPrimaryIndexByLower.putIfAbsent(lower, () => index);
        if (_rosterByLower.containsKey(lower) &&
            !_firstIndexByLower.containsKey(lower)) {
          _firstIndexByLower[lower] = index;
          introduces.add(target);
        }
        direct.add((sender.name, target.name));
        _recordEdge(_directAt, (sender.name, target.name), index);
      }
    }

    if (isAll) {
      // Only primary members visible at broadcast time; no future leakage.
      final broadcastTargets = <String>{..._visibleDuringIngest};
      for (final token in mentionTargets) {
        final lower = _normalize(token);
        final member =
            _primaryByLower[lower] ?? _primaryByLower[token.toLowerCase()];
        if (member != null) broadcastTargets.remove(member.name);
      }
      if (sender != null) {
        for (final target in broadcastTargets) {
          if (target == sender.name) continue;
          viaAll.add((sender.name, target));
          _recordEdge(_viaAllAt, (sender.name, target), index);
        }
      }
    }

    // Channel membership is recorded at the first appearance of a member so
    // group mentions match the roster at broadcast time, not the future.
    for (final member in introduces) {
      for (final channel in member.channels) {
        _channelMembers
            .putIfAbsent(channel.hashCode, () => <String>{})
            .add(member.name);
      }
    }
    for (final channel in message.channelMentions) {
      final members = _channelMembers[channel.toLowerCase().hashCode];
      if (members == null || sender == null) continue;
      for (final target in members) {
        if (_normalize(target) == agentLower) continue;
        if (!directTargets.add(target)) continue;
        direct.add((sender.name, target));
        _recordEdge(_directAt, (sender.name, target), index);
      }
    }

    final isReport = message.isDone || message.isStall;
    final assignedWorkers = _assignedWorkers(message);
    for (final worker in assignedWorkers) {
      _recordEvent(_assignments, worker, message.seq, index);
    }
    if (sender != null) {
      if (message.isDone) {
        _recordEvent(_done, agentLower, message.seq, index);
      } else if (message.isStall) {
        _recordEvent(_stall, agentLower, message.seq, index);
      }
    }
    _recordEvent(_posts, agentLower, message.seq, index);

    _indexed.add(
      _IndexedMessage(
        message: message,
        direct: direct,
        viaAll: viaAll,
        introduces: introduces,
        isReport: isReport,
      ),
    );
    _processedMessages++;
    _processedSinceReset++;
  }

  Set<String> _assignedWorkers(SwarmMessage message) {
    if (message.isDone || message.isStall) return const <String>{};
    final prefix = RegExp(r'^\s*((?:@[A-Za-z0-9_-]+\s+)+)')
        .firstMatch('${message.text.trim()} ');
    if (prefix == null) return const <String>{};
    final sender = _normalize(message.agent);
    final assigned = <String>{};
    for (final match in RegExp(
      r'@([A-Za-z0-9_-]+)',
    ).allMatches(prefix.group(1)!)) {
      final name = _normalize(match.group(1)!);
      if (name == 'all') continue;
      final target = _rosterByLower[name];
      if (target == null) continue;
      final parent = target.parent == null ? null : _normalize(target.parent!);
      final isCoordinator =
          sender == 'coordinator' ||
          _primaryByLower[sender]?.role == SwarmMemberRole.coordinator;
      if (message.isBrief || isCoordinator || parent == sender) {
        assigned.add(target.name);
      }
    }
    return assigned;
  }

  static (int seq, int index)? _lastAtOrBefore(
    List<(int seq, int index)>? events,
    int seq,
  ) {
    if (events == null || events.isEmpty) return null;
    var low = 0;
    var high = events.length - 1;
    (int seq, int index)? result;
    while (low <= high) {
      final mid = low + ((high - low) >> 1);
      if (events[mid].$1 <= seq) {
        result = events[mid];
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  static int _countAtOrBefore(List<int> positions, int index) {
    var low = 0;
    var high = positions.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (positions[mid] <= index) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// Derives waiting edges from the latest outgoing mentions per member.
  ///
  /// A member is "waiting for" targets it most recently mentioned in a
  /// non-report post, unless those targets have since posted their own
  /// `[done]`/`[stall]` report. Only safe signals are included: no clock-based
  /// deadlock inference, no status guessing.
  Map<String, List<String>> _waitingForAt(
    int seq,
    int index,
    Map<String, SwarmMember> visible,
  ) {
    final result = <String, List<String>>{};
    for (final entry in visible.entries) {
      final memberName = entry.value.name;
      final lower = entry.key;
      final lastPost = _lastAtOrBefore(_posts[lower], seq);
      if (lastPost == null) continue;
      final lastIndex = lastPost.$2;
      final indexed = _indexed[lastIndex];
      if (indexed.isReport || indexed.direct.isEmpty) continue;

      final awaiting = <String>[];
      for (final (_, target) in indexed.direct) {
        if (target == memberName) continue;
        final targetLower = _normalize(target);
        if (!visible.containsKey(targetLower)) continue;
        final done = _lastAtOrBefore(_done[targetLower], seq);
        final stall = _lastAtOrBefore(_stall[targetLower], seq);
        final lastReportIndex = switch ((done, stall)) {
          ((final d?, final s?)) => d.$2 > s.$2 ? d.$2 : s.$2,
          ((final d?, null)) => d.$2,
          ((null, final s?)) => s.$2,
          _ => -1,
        };
        if (lastReportIndex > lastIndex) continue;
        awaiting.add(target);
      }
      if (awaiting.isNotEmpty) result[memberName] = awaiting;
    }
    return result;
  }

  SwarmTaskCompletion _completionAt(int seq, int index) {
    SwarmThreadAssignment makeAssignment(
      String worker,
      String id,
      String title,
    ) {
      final assignment = _lastAtOrBefore(_assignments[worker], seq);
      final assignedSeq = assignment?.$1 ?? 0;
      final workerLower = _normalize(worker);
      final done = _lastAtOrBefore(_done[workerLower], seq);
      final stall = _lastAtOrBefore(_stall[workerLower], seq);
      // Evidence with seq <= assignedSeq (the assignment post itself) is
      // ignored, exactly as computeSwarmTaskCompletion does.
      final doneSeq = done != null && done.$1 > assignedSeq ? done.$1 : null;
      final stallSeq = stall != null && stall.$1 > assignedSeq
          ? stall.$1
          : null;
      return SwarmThreadAssignment(
        worker: worker,
        threadId: id,
        threadTitle: title,
        task: _planTasks[worker] ?? '',
        assignedSeq: assignedSeq,
        doneSeq: doneSeq,
        stallSeq: stallSeq,
      );
    }

    final assignments = <SwarmThreadAssignment>[];
    final groups = <SwarmThreadGroup>[];
    for (final id in _planThreadOrder) {
      final groupAssignments = <SwarmThreadAssignment>[
        for (final worker in _planThreadWorkers[id] ?? const <String>[])
          makeAssignment(worker, id, _planThreadTitles[id] ?? ''),
      ];
      assignments.addAll(groupAssignments);
      groups.add(
        SwarmThreadGroup(
          id: id,
          title: _planThreadTitles[id] ?? id,
          goal: _planThreadGoals[id],
          assignments: groupAssignments,
          unassignedTasks: const <String>[],
        ),
      );
    }

    final unassignedWorkers = <String>[
      for (final worker in _planTasks.keys)
        if (!_planClaimedWorkers.contains(worker)) worker,
    ];
    final otherAssignments = <SwarmThreadAssignment>[
      for (final worker in unassignedWorkers) makeAssignment(worker, '', ''),
    ];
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

    final headSeq = index >= 0 ? _seqs[index] : 0;
    return SwarmTaskCompletion(
      total: _planTasks.length,
      done: assignments.where((a) => a.isDone).length,
      groups: groups,
      assignments: assignments,
      unassignedTasks: unassignedWorkers,
      headSeq: headSeq,
    );
  }

  /// Builds the immutable frame at [seq] without replaying the whole board.
  SwarmFrame frameAt(int seq, {bool expandAll = false}) {
    final index = indexAtOrBefore(seq);
    // Unambiguous encoding: even keys are normal, odd keys are expandAll.
    final key = seq * 2 + (expandAll ? 1 : 0);
    final cached = _frameCache[key];
    if (cached != null) {
      _cacheOrder.remove(key);
      _cacheOrder.insert(0, key);
      return cached;
    }

    final isLiveHead =
        index >= 0 &&
        index == _messages.length - 1 &&
        seq >= _messages[index].seq;
    final visible = <String, SwarmMember>{};

    if (isLiveHead) {
      visible[_normalize(_coordinator.name)] = _coordinator;
      for (final member in _roster) {
        visible[_normalize(member.name)] = member;
      }
    } else {
      // Coordinator is allowed at seq 0 (the empty board) even before any
      // post; at seq > 0 it appears only once first seen.
      final coordinatorKey = _normalize(_coordinator.name);
      final coordinatorFirst = _firstPrimaryIndexByLower[coordinatorKey];
      if (index < 0 ||
          (coordinatorFirst != null && coordinatorFirst <= index)) {
        visible[coordinatorKey] = _coordinator;
      }
      // O(workers) per frame using the first-seen index, not O(n) replay.
      for (final entry in _firstIndexByLower.entries) {
        if (entry.value > index) continue;
        final member = _rosterByLower[entry.key];
        if (member != null) visible[entry.key] = member;
      }
    }

    final latestPosts = <String, SwarmMessage>{};
    for (final entry in visible.entries) {
      final post = _lastAtOrBefore(_posts[entry.key], seq);
      if (post != null) {
        latestPosts[entry.value.name] = _messages[post.$2];
      }
    }

    final edges = <SwarmEdge>[];
    for (var slot = 0; slot < _edgeKeys.length; slot++) {
      final key = _edgeKeys[slot];
      final direct = _countAtOrBefore(_directAt[key] ?? const <int>[], index);
      var viaAll = 0;
      if (expandAll) {
        viaAll = _countAtOrBefore(_viaAllAt[key] ?? const <int>[], index);
      }
      if (direct > 0 || viaAll > 0) {
        edges.add(
          SwarmEdge(
            from: key.$1,
            to: key.$2,
            directCount: direct,
            viaAllCount: viaAll,
          ),
        );
      }
    }
    edges.sort((a, b) {
      final c = a.from.compareTo(b.from);
      return c != 0 ? c : a.to.compareTo(b.to);
    });

    final waitingFor = _waitingForAt(seq, index, visible);
    final frame = SwarmFrame(
      seq: seq,
      message: index >= 0 ? _messages[index] : null,
      completion: _completionAt(seq, index),
      members: List<SwarmMember>.unmodifiable(visible.values),
      edges: List<SwarmEdge>.unmodifiable(edges),
      latestPosts: Map<String, SwarmMessage>.unmodifiable(latestPosts),
      visibleNames: Set<String>.unmodifiable(visible.keys),
      waitingFor: Map<String, List<String>>.unmodifiable(
        waitingFor.map(
          (key, value) => MapEntry(key, List<String>.unmodifiable(value)),
        ),
      ),
    );
    _frameCache[key] = frame;
    _cacheOrder.insert(0, key);
    while (_cacheOrder.length > maxCachedFrames) {
      _frameCache.remove(_cacheOrder.removeLast());
    }
    return frame;
  }
}
