import 'dart:convert';

final _slashedDrive = RegExp(r'^/[A-Za-z]:([/\\]|$)');

/// Strips a URL-style leading `/` before a Windows drive letter
/// (`/E:/Data/...` -> `E:/Data/...`) emitted by ACP over file URIs on Windows.
String normalizeAcpPath(String path) =>
    _slashedDrive.hasMatch(path) ? path.substring(1) : path;

/// Lifecycle state of a member in an Antigravity native swarm.
enum SwarmMemberStatus {
  working,
  waiting,
  stopped,
  killed;

  static SwarmMemberStatus parse(String? raw) => switch (raw?.toLowerCase()) {
    'working' || 'running' || 'active' => SwarmMemberStatus.working,
    'waiting' => SwarmMemberStatus.waiting,
    'killed' => SwarmMemberStatus.killed,
    _ => SwarmMemberStatus.stopped,
  };
}

final _narratorNamePattern = RegExp(r'^narrator(-\d+)?$');
final _monitorNamePattern = RegExp(r'^monitor(-\d+)?$');
final _donePrefixPattern = RegExp(
  r'^(?:@[A-Za-z0-9_#-]+\s+)*\[done\](?:\s|$)',
  caseSensitive: false,
);
final _stallPrefixPattern = RegExp(
  r'^(?:@[A-Za-z0-9_#-]+\s+)*\[stall\](?:\s|$)',
  caseSensitive: false,
);
final _shardGroupPattern = RegExp(r'^(.+)-\d+$');
final _quotaErrorPattern = RegExp(
  r'RESOURCE_EXHAUSTED|429|quota|rate.?limit',
  caseSensitive: false,
);
final _pathSepPattern = RegExp(r'[/\\]');

/// Functional role of a swarm member.
enum SwarmMemberRole {
  coordinator,
  worker,
  narrator,
  monitor;

  bool get isAuxiliary => this == narrator || this == monitor;

  static SwarmMemberRole parse(String? raw, String name) {
    switch (raw?.toLowerCase()) {
      case 'coordinator':
        return SwarmMemberRole.coordinator;
      case 'narrator':
        return SwarmMemberRole.narrator;
      case 'monitor':
        return SwarmMemberRole.monitor;
      case 'worker':
        if (_narratorNamePattern.hasMatch(name)) {
          return SwarmMemberRole.narrator;
        }
        if (_monitorNamePattern.hasMatch(name)) {
          return SwarmMemberRole.monitor;
        }
        return SwarmMemberRole.worker;
    }
    if (name == 'coordinator') return SwarmMemberRole.coordinator;
    if (_narratorNamePattern.hasMatch(name)) {
      return SwarmMemberRole.narrator;
    }
    if (_monitorNamePattern.hasMatch(name)) {
      return SwarmMemberRole.monitor;
    }
    return SwarmMemberRole.worker;
  }
}

/// A single member (coordinator or worker) of an Antigravity swarm.
class SwarmMember {
  const SwarmMember({
    required this.name,
    required this.conversationId,
    required this.role,
    required this.status,
    this.model,
    this.workspaceMode = 'inherit',
    this.channels = const [],
    this.wakeMode,
    this.waitSince = 0,
    this.lastReadSeq = 0,
    this.postsCount = 0,
    this.unreadCount = 0,
    this.stepsCount = 0,
    this.currentActivity,
    this.lastPostSeq,
    this.lastPostTime,
    this.failure,
    this.failureIsQuota = false,
    this.brief,
    this.totalTokens = 0,
    this.steps = const [],
  });

  final String name;
  final String conversationId;
  final SwarmMemberRole role;
  final SwarmMemberStatus status;
  final String? model;
  final String workspaceMode;
  final List<String> channels;
  final String? wakeMode;
  final int waitSince;
  final int lastReadSeq;
  final int postsCount;
  final int unreadCount;
  final int stepsCount;
  final String? currentActivity;
  final int? lastPostSeq;
  final String? lastPostTime;
  final String? failure;
  final bool failureIsQuota;
  final String? brief;
  final int totalTokens;
  final List<SwarmWorkerStep> steps;

  bool get isWorking => status == SwarmMemberStatus.working;
  bool get isKilled => status == SwarmMemberStatus.killed;

  Map<String, Object?> toJson() => {
    'name': name,
    'conversationId': conversationId,
    'role': role.name,
    'status': status.name,
    if (model != null) 'model': model,
    'workspaceMode': workspaceMode,
    if (channels.isNotEmpty) 'channels': channels,
    if (wakeMode != null) 'wakeMode': wakeMode,
    'waitSince': waitSince,
    'lastReadSeq': lastReadSeq,
    'postsCount': postsCount,
    'unreadCount': unreadCount,
    'stepsCount': stepsCount,
    if (currentActivity != null) 'currentActivity': currentActivity,
    if (lastPostSeq != null) 'lastPostSeq': lastPostSeq,
    if (lastPostTime != null) 'lastPostTime': lastPostTime,
    if (failure != null) 'failure': failure,
    if (failureIsQuota) 'failureIsQuota': true,
    if (brief != null) 'brief': brief,
    if (totalTokens > 0) 'totalTokens': totalTokens,
    if (steps.isNotEmpty) 'steps': [for (final s in steps) s.toJson()],
  };

  factory SwarmMember.fromJson(Map<String, Object?> json) {
    final name = '${json['name'] ?? ''}';
    return SwarmMember(
      name: name,
      conversationId: '${json['conversationId'] ?? ''}',
      role: SwarmMemberRole.parse(json['role'] as String?, name),
      status: SwarmMemberStatus.parse(json['status'] as String?),
      model: json['model'] as String?,
      workspaceMode: json['workspaceMode'] as String? ?? 'inherit',
      channels: [for (final c in json['channels'] as List? ?? const []) '$c'],
      wakeMode: json['wakeMode'] as String?,
      waitSince: (json['waitSince'] as num?)?.toInt() ?? 0,
      lastReadSeq: (json['lastReadSeq'] as num?)?.toInt() ?? 0,
      postsCount: (json['postsCount'] as num?)?.toInt() ?? 0,
      unreadCount: (json['unreadCount'] as num?)?.toInt() ?? 0,
      stepsCount: (json['stepsCount'] as num?)?.toInt() ?? 0,
      currentActivity: json['currentActivity'] as String?,
      lastPostSeq: (json['lastPostSeq'] as num?)?.toInt(),
      lastPostTime: json['lastPostTime'] as String?,
      failure: json['failure'] as String?,
      failureIsQuota: json['failureIsQuota'] == true,
      brief: json['brief'] as String?,
      totalTokens: (json['totalTokens'] as num?)?.toInt() ?? 0,
      steps: [
        for (final raw in json['steps'] as List? ?? const [])
          if (raw is Map) SwarmWorkerStep.fromJson(raw.cast<String, Object?>()),
      ],
    );
  }
}

/// One post on the swarm's shared append-only message board (`board.jsonl`).
class SwarmMessage {
  const SwarmMessage({
    required this.seq,
    required this.agent,
    required this.text,
    this.time,
    this.timestamp,
    this.kind,
    this.channel = 'main',
    this.mentions = const [],
    this.channelMentions = const [],
    this.isAll = false,
  });

  final int seq;
  final String agent;
  final String text;
  final String? time;
  final DateTime? timestamp;
  final String? kind;
  final String channel;
  final List<String> mentions;
  final List<String> channelMentions;
  final bool isAll;

  bool get isBrief => kind == 'brief';
  bool get isDone => !isBrief && _donePrefixPattern.hasMatch(text.trim());
  bool get isStall => !isBrief && _stallPrefixPattern.hasMatch(text.trim());

  Map<String, Object?> toJson() => {
    'seq': seq,
    'agent': agent,
    'text': text,
    if (time != null) 'time': time,
    if (timestamp != null) 'timestamp': timestamp!.millisecondsSinceEpoch,
    if (kind != null) 'kind': kind,
    'channel': channel,
    if (mentions.isNotEmpty) 'mentions': mentions,
    if (channelMentions.isNotEmpty) 'channelMentions': channelMentions,
    if (isAll) 'isAll': true,
  };

  factory SwarmMessage.fromJson(Map<String, Object?> json) => SwarmMessage(
    seq: (json['seq'] as num?)?.toInt() ?? 0,
    agent: '${json['agent'] ?? ''}',
    text: '${json['text'] ?? ''}',
    time: json['time'] as String?,
    timestamp: switch (json['timestamp']) {
      final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      _ => parseBoardTime(json['time'] as String?),
    },
    kind: json['kind'] as String?,
    channel: json['channel'] as String? ?? 'main',
    mentions: [for (final m in json['mentions'] as List? ?? const []) '$m'],
    channelMentions: [
      for (final c in json['channelMentions'] as List? ?? const []) '$c',
    ],
    isAll: json['isAll'] == true,
  );
}

/// A named board channel when a large swarm splits into work-area channels.
class SwarmChannel {
  const SwarmChannel({
    required this.name,
    this.topic,
    this.archived = false,
    this.postCount = 0,
  });

  final String name;
  final String? topic;
  final bool archived;
  final int postCount;

  Map<String, Object?> toJson() => {
    'name': name,
    if (topic != null) 'topic': topic,
    if (archived) 'archived': true,
    'postCount': postCount,
  };

  factory SwarmChannel.fromJson(Map<String, Object?> json) => SwarmChannel(
    name: '${json['name'] ?? 'main'}',
    topic: json['topic'] as String?,
    archived: json['archived'] == true,
    postCount: (json['postCount'] as num?)?.toInt() ?? 0,
  );
}

/// Directed @mention communication edge between two swarm members.
class SwarmEdge {
  const SwarmEdge({
    required this.from,
    required this.to,
    required this.directCount,
    this.viaAllCount = 0,
  });

  final String from;
  final String to;
  final int directCount;
  final int viaAllCount;

  int get totalCount => directCount + viaAllCount;

  Map<String, Object?> toJson() => {
    'from': from,
    'to': to,
    'directCount': directCount,
    if (viaAllCount > 0) 'viaAllCount': viaAllCount,
  };

  factory SwarmEdge.fromJson(Map<String, Object?> json) => SwarmEdge(
    from: '${json['from'] ?? ''}',
    to: '${json['to'] ?? ''}',
    directCount: (json['directCount'] as num?)?.toInt() ?? 0,
    viaAllCount: (json['viaAllCount'] as num?)?.toInt() ?? 0,
  );
}

/// A workstream thread in `plan.json` (written by coordinator via `swarm_pane`).
class SwarmPlanThread {
  const SwarmPlanThread({
    required this.id,
    required this.title,
    this.goal,
    this.tasks = const [],
  });

  final String id;
  final String title;
  final String? goal;
  final List<String> tasks;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    if (goal != null) 'goal': goal,
    'tasks': tasks,
  };

  factory SwarmPlanThread.fromJson(Map<String, Object?> json) =>
      SwarmPlanThread(
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        goal: json['goal'] as String?,
        tasks: [for (final t in json['tasks'] as List? ?? const []) '$t'],
      );
}

/// Coordinator-authored overview plan (`plan.json`).
class SwarmPlan {
  const SwarmPlan({
    this.goalTitle,
    this.goalLine,
    this.tasks = const {},
    this.threads = const [],
  });

  final String? goalTitle;
  final String? goalLine;
  final Map<String, String> tasks;
  final List<SwarmPlanThread> threads;

  Map<String, Object?> toJson() => {
    if (goalTitle != null || goalLine != null)
      'goal': {
        if (goalTitle != null) 'title': goalTitle,
        if (goalLine != null) 'line': goalLine,
      },
    if (tasks.isNotEmpty) 'tasks': tasks,
    if (threads.isNotEmpty) 'threads': [for (final t in threads) t.toJson()],
  };

  factory SwarmPlan.fromJson(Map<String, Object?> json) {
    final goal = json['goal'] as Map?;
    final rawTasks = json['tasks'] as Map? ?? const {};
    return SwarmPlan(
      goalTitle: goal?['title'] as String?,
      goalLine: goal?['line'] as String?,
      tasks: {
        for (final entry in rawTasks.entries) '${entry.key}': '${entry.value}',
      },
      threads: [
        for (final t in json['threads'] as List? ?? const [])
          if (t is Map) SwarmPlanThread.fromJson(t.cast<String, Object?>()),
      ],
    );
  }
}

/// Cause of an Antigravity native swarm stall when every live non-auxiliary
/// member has parked without finishing the job.
enum SwarmStallKind {
  /// A live worker failed (error or quota exhaustion) while the rest parked.
  memberFailed,

  /// The stall monitor posted an unresolved `[stall]` alert on the board.
  explicitStall,

  /// One or more live workers were `@mentioned` (or briefed) after their last
  /// post and parked without replying.
  unansweredMention,

  /// Non-brief board posts exist after the coordinator's `lastReadSeq`.
  unreadByCoordinator,
}

/// Diagnostic summary produced by [SwarmSnapshot.stall] when the swarm has
/// deadlocked or parked mid-task.
class SwarmStall {
  const SwarmStall({
    required this.kind,
    this.members = const [],
    this.refSeq,
    this.unreadCount = 0,
    this.isQuota = false,
    this.detail,
  });

  final SwarmStallKind kind;
  final List<String> members;
  final int? refSeq;
  final int unreadCount;
  final bool isQuota;
  final String? detail;

  String? get primaryMember => members.isEmpty ? null : members.first;

  @override
  bool operator ==(Object other) =>
      other is SwarmStall &&
      other.kind == kind &&
      other.refSeq == refSeq &&
      other.unreadCount == unreadCount &&
      other.isQuota == isQuota &&
      other.detail == detail &&
      other.members.length == members.length &&
      [for (var i = 0; i < members.length; i++) other.members[i] == members[i]]
          .every((same) => same);

  @override
  int get hashCode => Object.hash(
    kind,
    Object.hashAll(members),
    refSeq,
    unreadCount,
    isQuota,
    detail,
  );
}

/// An attention/alert item in `view.json` or derived from member failures.
class SwarmAttention {
  const SwarmAttention({
    required this.id,
    required this.kind,
    required this.severity,
    required this.title,
    this.why,
    this.member,
    this.refSeq,
  });

  final String id;
  final String
  kind; // decision | failure | review | stuck | quota | error | fyi
  final String severity; // high | med | low
  final String title;
  final String? why;
  final String? member;
  final int? refSeq;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'severity': severity,
    'title': title,
    if (why != null) 'why': why,
    if (member != null) 'member': member,
    if (refSeq != null) 'refSeq': refSeq,
  };

  factory SwarmAttention.fromJson(Map<String, Object?> json) {
    int? refSeq = (json['refSeq'] as num?)?.toInt();
    String? member = json['member'] as String?;
    if (json['refs'] case final List refs) {
      for (final r in refs) {
        if (r is Map) {
          refSeq ??= (r['seq'] as num?)?.toInt();
          member ??= r['member'] as String?;
        }
      }
    }
    return SwarmAttention(
      id: '${json['id'] ?? ''}',
      kind: '${json['kind'] ?? 'fyi'}',
      severity: '${json['severity'] ?? 'med'}',
      title: '${json['title'] ?? ''}',
      why: json['why'] as String?,
      member: member,
      refSeq: refSeq,
    );
  }
}

/// A workstream item from `view.json`.
class SwarmWorkstream {
  const SwarmWorkstream({
    required this.id,
    required this.title,
    required this.state,
    this.owners = const [],
    this.note,
  });

  final String id;
  final String title;
  final String state; // queued | active | blocked | review | done | failed
  final List<String> owners;
  final String? note;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'state': state,
    if (owners.isNotEmpty) 'owners': owners,
    if (note != null) 'note': note,
  };

  factory SwarmWorkstream.fromJson(Map<String, Object?> json) =>
      SwarmWorkstream(
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? ''}',
        state: '${json['state'] ?? 'active'}',
        owners: [for (final o in json['owners'] as List? ?? const []) '$o'],
        note: json['note'] as String?,
      );
}

/// Narrator-authored structured overview (`view.json`).
class SwarmOverviewData {
  const SwarmOverviewData({
    this.headline,
    this.phaseLabel,
    this.phaseIndex,
    this.phaseTotal,
    this.attention = const [],
    this.workstreams = const [],
    this.milestones = const [],
    this.risks = const [],
  });

  final String? headline;
  final String? phaseLabel;
  final int? phaseIndex;
  final int? phaseTotal;
  final List<SwarmAttention> attention;
  final List<SwarmWorkstream> workstreams;
  final List<String> milestones;
  final List<String> risks;

  Map<String, Object?> toJson() => {
    if (headline != null) 'headline': headline,
    if (phaseLabel != null)
      'phase': {
        'label': phaseLabel,
        if (phaseIndex != null) 'index': phaseIndex,
        if (phaseTotal != null) 'total': phaseTotal,
      },
    if (attention.isNotEmpty)
      'attention': [for (final a in attention) a.toJson()],
    if (workstreams.isNotEmpty)
      'workstreams': [for (final w in workstreams) w.toJson()],
    if (milestones.isNotEmpty) 'milestones': milestones,
    if (risks.isNotEmpty) 'risks': risks,
  };

  factory SwarmOverviewData.fromJson(Map<String, Object?> json) {
    final phase = json['phase'] as Map?;
    return SwarmOverviewData(
      headline: json['headline'] as String?,
      phaseLabel: phase?['label'] as String?,
      phaseIndex: (phase?['index'] as num?)?.toInt(),
      phaseTotal: (phase?['total'] as num?)?.toInt(),
      attention: [
        for (final a in json['attention'] as List? ?? const [])
          if (a is Map) SwarmAttention.fromJson(a.cast<String, Object?>()),
      ],
      workstreams: [
        for (final w in json['workstreams'] as List? ?? const [])
          if (w is Map) SwarmWorkstream.fromJson(w.cast<String, Object?>()),
      ],
      milestones: [
        for (final m in json['milestones'] as List? ?? const [])
          if (m is Map && m['text'] != null)
            '${m['text']}'
          else if (m is String)
            m,
      ],
      risks: [
        for (final r in json['risks'] as List? ?? const [])
          if (r is Map && r['text'] != null)
            '${r['text']}'
          else if (r is String)
            r,
      ],
    );
  }
}

/// One model call's token usage extracted from a `PLANNER_RESPONSE` line in an
/// Antigravity `transcript.jsonl`.
class WorkerUsageEntry {
  const WorkerUsageEntry({
    required this.stepIndex,
    this.time,
    this.model,
    this.inputTokens = 0,
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
    this.outputTokens = 0,
    this.reasoningTokens = 0,
  });

  final int stepIndex;
  final String? time;
  final String? model;
  final int inputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int outputTokens;
  final int reasoningTokens;

  int get totalTokens =>
      inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens;
}

/// One step from a worker's compact `transcript.jsonl`.
class SwarmWorkerStep {
  const SwarmWorkerStep({
    required this.index,
    required this.kind,
    required this.title,
    this.detail,
    this.time,
    this.model,
    this.toolName,
    this.path,
    this.target,
    this.range,
    this.isError = false,
    this.inputTokens = 0,
    this.cacheReadTokens = 0,
    this.outputTokens = 0,
  });

  final int index;
  final String kind; // thought | tool | reply | system | error
  final String title;
  final String? detail;
  final String? time;
  final String? model;
  final String? toolName;
  final String? path;
  final String? target;
  final String? range;
  final bool isError;
  final int inputTokens;
  final int cacheReadTokens;
  final int outputTokens;

  Map<String, Object?> toJson() => {
    'index': index,
    'kind': kind,
    'title': title,
    if (detail != null) 'detail': detail,
    if (time != null) 'time': time,
    if (model != null) 'model': model,
    if (toolName != null) 'toolName': toolName,
    if (path != null) 'path': path,
    if (target != null) 'target': target,
    if (range != null) 'range': range,
    if (isError) 'isError': true,
    if (inputTokens > 0) 'inputTokens': inputTokens,
    if (cacheReadTokens > 0) 'cacheReadTokens': cacheReadTokens,
    if (outputTokens > 0) 'outputTokens': outputTokens,
  };

  factory SwarmWorkerStep.fromJson(Map<String, Object?> json) =>
      SwarmWorkerStep(
        index: (json['index'] as num?)?.toInt() ?? 0,
        kind: '${json['kind'] ?? 'tool'}',
        title: '${json['title'] ?? ''}',
        detail: json['detail'] as String?,
        time: json['time'] as String?,
        model: json['model'] as String?,
        toolName: json['toolName'] as String?,
        path: json['path'] as String?,
        target: json['target'] as String?,
        range: json['range'] as String?,
        isError: json['isError'] == true,
        inputTokens: (json['inputTokens'] as num?)?.toInt() ?? 0,
        cacheReadTokens: (json['cacheReadTokens'] as num?)?.toInt() ?? 0,
        outputTokens: (json['outputTokens'] as num?)?.toInt() ?? 0,
      );
}

/// Complete live snapshot of an Antigravity native swarm.
class SwarmSnapshot {
  const SwarmSnapshot({
    required this.swarmId,
    required this.title,
    this.brainDir,
    this.members = const [],
    this.messages = const [],
    this.channels = const [],
    this.edges = const [],
    this.plan,
    this.overview,
    this.updatedAt,
  });

  final String swarmId;
  final String title;

  /// Root `brain/` directory on disk for loading worker transcripts on demand.
  final String? brainDir;
  final List<SwarmMember> members;
  final List<SwarmMessage> messages;
  final List<SwarmChannel> channels;
  final List<SwarmEdge> edges;
  final SwarmPlan? plan;
  final SwarmOverviewData? overview;
  final DateTime? updatedAt;

  int get headSeq => messages.isEmpty ? 0 : messages.last.seq;

  /// Non-auxiliary members (coordinator + task workers) for summary counts.
  List<SwarmMember> get primaryMembers => [
    for (final m in members)
      if (!m.role.isAuxiliary) m,
  ];

  int get activeCount =>
      primaryMembers.where((m) => m.status == SwarmMemberStatus.working).length;

  int get waitingCount =>
      primaryMembers.where((m) => m.status == SwarmMemberStatus.waiting).length;

  int get killedCount =>
      primaryMembers.where((m) => m.status == SwarmMemberStatus.killed).length;

  bool get hasActiveWorkers =>
      members.any((m) => m.role != SwarmMemberRole.coordinator && m.isWorking);

  bool get isCompleted {
    if (messages.isEmpty) return false;
    final lastCoord = messages.reversed
        .where((m) => m.agent == 'coordinator')
        .firstOrNull;
    return !hasActiveWorkers &&
        (lastCoord?.isDone == true ||
            (primaryMembers.length > 1 &&
                primaryMembers
                    .where((m) => m.role == SwarmMemberRole.worker)
                    .every((m) => m.isKilled)));
  }

  /// Default quiet period after the latest board timestamp before inferring
  /// [SwarmStallKind.unansweredMention] or [SwarmStallKind.unreadByCoordinator]
  /// so normal short turn handoffs do not flash a stall banner.
  static const Duration defaultStallGracePeriod = Duration(seconds: 30);

  /// Latest parseable timestamp across [messages], or `null` if none carry one.
  DateTime? get latestMessageTime {
    DateTime? latest;
    for (final msg in messages) {
      final ts = msg.timestamp;
      if (ts != null && (latest == null || ts.isAfter(latest))) {
        latest = ts;
      }
    }
    return latest;
  }

  /// Diagnoses whether the swarm has stalled/deadlocked with every live member
  /// parked while work remains unresolved.
  ///
  /// Returns `null` while any member is working, when the swarm has completed,
  /// during [defaultStallGracePeriod] after the latest board timestamp (for
  /// inferred mention/unread stalls), or when the coordinator has read all
  /// posts including a worker `[done]` handoff with no newer unresolved
  /// mentions.
  SwarmStall? get stall => stallAt();

  /// Same as [stall], evaluated against [now] and [gracePeriod].
  SwarmStall? stallAt({
    DateTime? now,
    Duration gracePeriod = defaultStallGracePeriod,
  }) {
    if (messages.isEmpty || isCompleted) return null;
    if (activeCount > 0 || hasActiveWorkers) return null;

    // Exclude killed and manually stopped / stale historical workers.
    final liveWorkers = [
      for (final m in primaryMembers)
        if (m.role == SwarmMemberRole.worker &&
            m.status == SwarmMemberStatus.waiting)
          m,
    ];
    if (liveWorkers.isEmpty) return null;

    final coordinator = primaryMembers
        .where(
          (m) =>
              m.role == SwarmMemberRole.coordinator &&
              m.status == SwarmMemberStatus.waiting,
        )
        .firstOrNull;
    final workerByName = {for (final w in liveWorkers) w.name: w};

    // 1. Live worker failure or quota exhaustion while the swarm has stopped.
    final failed = [
      for (final w in liveWorkers)
        if (w.failure != null && w.failure!.trim().isNotEmpty) w,
    ];
    if (failed.isNotEmpty) {
      final primary = failed.firstWhere(
        (w) => w.failureIsQuota,
        orElse: () => failed.first,
      );
      return SwarmStall(
        kind: SwarmStallKind.memberFailed,
        members: [for (final w in failed) w.name],
        refSeq: primary.lastPostSeq,
        isQuota: primary.failureIsQuota,
        detail: primary.failure,
      );
    }

    // 2. Unresolved `[stall]` alert at the highest-seq non-brief board post.
    SwarmMessage? lastNonBrief;
    for (final msg in messages) {
      if (!msg.isBrief &&
          (lastNonBrief == null || msg.seq >= lastNonBrief.seq)) {
        lastNonBrief = msg;
      }
    }
    if (lastNonBrief != null && lastNonBrief.isStall) {
      return SwarmStall(
        kind: SwarmStallKind.explicitStall,
        members: [
          for (final name in lastNonBrief.mentions)
            if (name == 'coordinator' || workerByName.containsKey(name)) name,
        ],
        refSeq: lastNonBrief.seq,
      );
    }

    // Wait out the grace period before reporting inferred handoff/unread stalls
    // when board posts carry timestamps.
    final latestTime = latestMessageTime;
    if (latestTime != null && gracePeriod > Duration.zero) {
      final elapsed = (now ?? DateTime.now()).difference(latestTime);
      if (elapsed < gracePeriod) return null;
    }

    final coordRead = coordinator?.lastReadSeq ?? 0;
    final unreadByCoord = coordinator == null
        ? 0
        : messages.where((m) => !m.isBrief && m.seq > coordRead).length;

    // Messages at or before a `[done]` handoff to the coordinator that the
    // coordinator has already read are considered resolved; earlier peer
    // mentions before the coordinator's latest non-brief direction are also
    // superseded.
    var resolvedDoneSeq = 0;
    var lastCoordNonBriefSeq = 0;
    for (final msg in messages) {
      if (!msg.isBrief &&
          msg.agent == 'coordinator' &&
          msg.seq > lastCoordNonBriefSeq) {
        lastCoordNonBriefSeq = msg.seq;
      }
      if (coordinator != null &&
          msg.isDone &&
          msg.agent != 'coordinator' &&
          msg.mentions.contains('coordinator') &&
          coordRead >= msg.seq &&
          msg.seq > resolvedDoneSeq) {
        resolvedDoneSeq = msg.seq;
      }
    }

    // 3. Unanswered `@mention` / `@all` (or brief) to a live worker after its
    // last post. Scan without early breaks so out-of-order sequences never
    // mask newer unresolved handoffs.
    SwarmMessage? latestUnansweredMsg;
    List<String>? latestUnanswered;
    for (final msg in messages.reversed) {
      if (msg.seq <= resolvedDoneSeq) continue;
      if (lastCoordNonBriefSeq > 0 && msg.seq < lastCoordNonBriefSeq) continue;
      if (msg.isDone || msg.isStall) continue;
      if (latestUnansweredMsg != null && msg.seq <= latestUnansweredMsg.seq) {
        continue;
      }
      final targets = <String>{
        ...msg.mentions,
        if (msg.isAll) ...workerByName.keys,
      };
      final unanswered = <String>[];
      for (final target in targets) {
        if (target == msg.agent) continue;
        final worker = workerByName[target];
        if (worker == null) continue;
        if ((worker.lastPostSeq ?? 0) < msg.seq) {
          unanswered.add(worker.name);
        }
      }
      if (unanswered.isNotEmpty) {
        unanswered.sort((a, b) {
          final sa = workerByName[a]!.lastPostSeq ?? 0;
          final sb = workerByName[b]!.lastPostSeq ?? 0;
          final c = sa.compareTo(sb);
          return c != 0 ? c : a.compareTo(b);
        });
        latestUnansweredMsg = msg;
        latestUnanswered = unanswered;
      }
    }
    if (latestUnansweredMsg != null && latestUnanswered != null) {
      return SwarmStall(
        kind: SwarmStallKind.unansweredMention,
        members: latestUnanswered,
        refSeq: latestUnansweredMsg.seq,
        unreadCount: unreadByCoord,
      );
    }

    // 4. Coordinator never read newer non-brief posts before the swarm parked.
    if (coordinator != null && unreadByCoord > 0 && lastNonBrief != null) {
      return SwarmStall(
        kind: SwarmStallKind.unreadByCoordinator,
        members: const ['coordinator'],
        refSeq: lastNonBrief.seq,
        unreadCount: unreadByCoord,
      );
    }

    return null;
  }

  /// Whether the swarm is currently diagnosed as stalled/deadlocked.
  bool get isStalled => stall != null;

  /// System-derived attention items from member errors/quotas/stalls, merged with view.
  List<SwarmAttention> get allAttention {
    final items = <SwarmAttention>[
      for (final m in members)
        if (m.failure case final failure? when !m.isKilled)
          SwarmAttention(
            id: 'sys-${m.name}',
            kind: m.failureIsQuota ? 'quota' : 'error',
            severity: 'high',
            title: m.failureIsQuota ? '${m.name} 额度耗尽，需切换模型' : '${m.name} 执行出错',
            why: failure,
            member: m.name,
          ),
      ...?overview?.attention,
    ];
    final currentStall = stall;
    if (currentStall != null &&
        currentStall.kind != SwarmStallKind.memberFailed &&
        !items.any((a) => a.kind == 'stuck')) {
      items.add(
        SwarmAttention(
          id: 'sys-stall',
          kind: 'stuck',
          severity: 'high',
          title: switch (currentStall.kind) {
            SwarmStallKind.unansweredMention =>
              '蜂群停滞：@${currentStall.primaryMember} 未响应 #${currentStall.refSeq}',
            SwarmStallKind.unreadByCoordinator =>
              '蜂群停滞：协调者有 ${currentStall.unreadCount} 条未读消息',
            SwarmStallKind.explicitStall => '蜂群停滞：#${currentStall.refSeq} 报告停滞',
            SwarmStallKind.memberFailed => '',
          },
          member: currentStall.primaryMember,
          refSeq: currentStall.refSeq,
        ),
      );
    }
    return items;
  }

  SwarmMember? memberNamed(String name) =>
      members.where((m) => m.name == name).firstOrNull;

  /// Recomputes edges for posts up to [maxSeq] (for interactive graph replay).
  List<SwarmEdge> edgesUpTo(int maxSeq, {bool expandAll = false}) =>
      computeSwarmEdges(
        messages.where((m) => m.seq <= maxSeq).toList(),
        members,
        expandAll: expandAll,
      );

  Map<String, Object?> toJson() => {
    'swarmId': swarmId,
    'title': title,
    if (brainDir != null) 'brainDir': brainDir,
    'members': [for (final m in members) m.toJson()],
    'messages': [for (final m in messages) m.toJson()],
    if (channels.isNotEmpty) 'channels': [for (final c in channels) c.toJson()],
    'edges': [for (final e in edges) e.toJson()],
    if (plan != null) 'plan': plan!.toJson(),
    if (overview != null) 'overview': overview!.toJson(),
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
  };

  factory SwarmSnapshot.fromJson(Map<String, Object?> json) => SwarmSnapshot(
    swarmId: '${json['swarmId'] ?? ''}',
    title: '${json['title'] ?? ''}',
    brainDir: json['brainDir'] as String?,
    members: [
      for (final m in json['members'] as List? ?? const [])
        if (m is Map) SwarmMember.fromJson(m.cast<String, Object?>()),
    ],
    messages: [
      for (final m in json['messages'] as List? ?? const [])
        if (m is Map) SwarmMessage.fromJson(m.cast<String, Object?>()),
    ],
    channels: [
      for (final c in json['channels'] as List? ?? const [])
        if (c is Map) SwarmChannel.fromJson(c.cast<String, Object?>()),
    ],
    edges: [
      for (final e in json['edges'] as List? ?? const [])
        if (e is Map) SwarmEdge.fromJson(e.cast<String, Object?>()),
    ],
    plan: switch (json['plan']) {
      final Map p => SwarmPlan.fromJson(p.cast<String, Object?>()),
      _ => null,
    },
    overview: switch (json['overview']) {
      final Map v => SwarmOverviewData.fromJson(v.cast<String, Object?>()),
      _ => null,
    },
    updatedAt: switch (json['updatedAt']) {
      final num ms => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      _ => null,
    },
  );
}

// --- Pure parsers (used by SwarmWatcher and unit tests) ----------------------

DateTime? parseBoardTime(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim().replaceFirst(' ', 'T'));
}

final _mentionPattern = RegExp(
  r'(?:^|[^\w-])@([A-Za-z0-9][A-Za-z0-9_-]{0,23})(?![\w-])',
);
final _channelMentionPattern = RegExp(
  r'(?:^|[^\w-])@#([a-z][a-z0-9-]{0,23})(?![\w-])',
  caseSensitive: false,
);

/// Precomputed lookup tables for extracting `@name` mentions against a fixed
/// roster without rebuilding maps/regexes per message.
class RosterMentionIndex {
  RosterMentionIndex(Set<String> rosterNames)
    : _lowerToCanonical = {
        for (final name in rosterNames) name.toLowerCase(): name,
      },
      _groups = _buildGroups(rosterNames);

  final Map<String, String> _lowerToCanonical;
  final Map<String, List<String>> _groups;

  static Map<String, List<String>> _buildGroups(Set<String> rosterNames) {
    final groups = <String, List<String>>{};
    for (final name in rosterNames) {
      final match = _shardGroupPattern.firstMatch(name);
      if (match != null) {
        groups.putIfAbsent(match.group(1)!.toLowerCase(), () => []).add(name);
      }
    }
    return groups;
  }

  ({List<String> mentions, List<String> channels, bool isAll}) parse(
    String text,
  ) {
    if (!text.contains('@')) {
      return const (mentions: [], channels: [], isAll: false);
    }
    final mentions = <String>[];
    final seen = <String>{};
    var isAll = false;
    for (final match in _mentionPattern.allMatches(text)) {
      final token = match.group(1)!;
      final lower = token.toLowerCase();
      if (lower == 'all') {
        isAll = true;
        continue;
      }
      if (_lowerToCanonical[lower] case final canonical?) {
        if (seen.add(canonical)) mentions.add(canonical);
      } else if (_groups[lower] case final shards?) {
        for (final shard in shards) {
          if (seen.add(shard)) mentions.add(shard);
        }
      }
    }
    final channels = <String>[];
    if (text.contains('@#')) {
      final seenChannels = <String>{};
      for (final match in _channelMentionPattern.allMatches(text)) {
        final ch = match.group(1)!.toLowerCase();
        if (seenChannels.add(ch)) channels.add(ch);
      }
    }
    return (mentions: mentions, channels: channels, isAll: isAll);
  }
}

/// Extracts `@name`, `@all`, and `@#channel` references from a board message.
({List<String> mentions, List<String> channels, bool isAll}) parseMentions(
  String text,
  Set<String> rosterNames,
) => RosterMentionIndex(rosterNames).parse(text);

/// Computes directed communication edges between non-auxiliary swarm members.
List<SwarmEdge> computeSwarmEdges(
  List<SwarmMessage> messages,
  List<SwarmMember> members, {
  bool expandAll = false,
}) {
  final auxNames = {
    for (final m in members)
      if (m.role.isAuxiliary) m.name,
  };
  final primaryNames = [
    for (final m in members)
      if (!m.role.isAuxiliary) m.name,
  ];
  final direct = <(String, String), int>{};
  final viaAll = <(String, String), int>{};
  for (final msg in messages) {
    if (auxNames.contains(msg.agent)) continue;
    final directTargets = <String>{};
    for (final target in msg.mentions) {
      if (target == msg.agent || auxNames.contains(target)) continue;
      if (directTargets.add(target)) {
        final key = (msg.agent, target);
        direct[key] = (direct[key] ?? 0) + 1;
      }
    }
    if (msg.isAll && expandAll) {
      for (final target in primaryNames) {
        if (target == msg.agent || directTargets.contains(target)) continue;
        final key = (msg.agent, target);
        viaAll[key] = (viaAll[key] ?? 0) + 1;
      }
    }
  }
  final allKeys = {...direct.keys, ...viaAll.keys}.toList()
    ..sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2.compareTo(b.$2);
    });
  return [
    for (final key in allKeys)
      SwarmEdge(
        from: key.$1,
        to: key.$2,
        directCount: direct[key] ?? 0,
        viaAllCount: viaAll[key] ?? 0,
      ),
  ];
}

/// Summary extracted from a member's `transcript.jsonl`.
class MemberTranscriptSummary {
  const MemberTranscriptSummary({
    this.stepsCount = 0,
    this.isWorking = false,
    this.hasTranscript = false,
    this.stale = false,
    this.currentActivity,
    this.failure,
    this.failureIsQuota = false,
    this.totalTokens = 0,
    this.steps = const [],
  });

  final int stepsCount;
  final bool isWorking;
  final bool hasTranscript;

  /// True when the transcript file was last written before the current agent
  /// process started, so the worker cannot still be running in this process.
  final bool stale;
  final String? currentActivity;
  final String? failure;
  final bool failureIsQuota;
  final int totalTokens;
  final List<SwarmWorkerStep> steps;
}

/// Single-pass incremental parser & summarizer for a worker's `transcript.jsonl`.
///
/// Decodes each JSONL line once, accumulates token totals and planner/step state,
/// and keeps only a bounded recent window of [SwarmWorkerStep] entries so long
/// transcripts do not grow memory without bound.
class WorkerTranscriptAccumulator {
  static const int maxRecentSteps = 120;
  static const int _compactThreshold = maxRecentSteps * 2;

  final List<SwarmWorkerStep> _steps = [];
  final List<int> _pendingTools = [];
  final List<WorkerUsageEntry> _usageEntries = [];
  int _totalStepsAdded = 0;
  int _totalTokens = 0;
  int _plannerSteps = 0;

  /// Usage entries extracted from committed `PLANNER_RESPONSE` lines in order.
  List<WorkerUsageEntry> get usageEntries => List.unmodifiable(_usageEntries);

  bool _hasLastStep = false;
  String _lastType = '';
  String _lastStatus = '';
  bool _lastHasToolCalls = false;
  String? _lastFailure;
  bool _lastFailureIsQuota = false;

  bool _hasLastPlanner = false;
  bool _lastPlannerCalledWait = false;
  String? _lastPlannerActivity;

  void reset() {
    _steps.clear();
    _pendingTools.clear();
    _usageEntries.clear();
    _totalStepsAdded = 0;
    _totalTokens = 0;
    _plannerSteps = 0;
    _hasLastStep = false;
    _lastType = '';
    _lastStatus = '';
    _lastHasToolCalls = false;
    _lastFailure = null;
    _lastFailureIsQuota = false;
    _hasLastPlanner = false;
    _lastPlannerCalledWait = false;
    _lastPlannerActivity = null;
  }

  /// Parses and ingests all lines in [content].
  void addContent(String content) {
    if (content.isEmpty) return;
    for (final line in const LineSplitter().convert(content)) {
      addLine(line);
    }
  }

  /// Parses and ingests a single JSONL line; ignores blank or malformed lines.
  void addLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return;
      _ingestMap(decoded.cast<String, Object?>());
    } on FormatException {
      // Partial trailing line while being written.
    }
  }

  void _ingestMap(Map<String, Object?> map) {
    final type = '${map['type'] ?? ''}';
    final status = '${map['status'] ?? ''}';
    _hasLastStep = true;
    _lastType = type;
    _lastStatus = status;

    final calls = map['tool_calls'] as List? ?? const [];
    _lastHasToolCalls = calls.isNotEmpty;

    if (type == 'ERROR_MESSAGE' || status == 'ERROR') {
      final failure = '${map['content'] ?? map['error'] ?? 'Turn failed'}';
      _lastFailure = failure;
      _lastFailureIsQuota = _quotaErrorPattern.hasMatch(failure);
    } else {
      _lastFailure = null;
      _lastFailureIsQuota = false;
    }

    if (type == 'PLANNER_RESPONSE') {
      _plannerSteps++;
      _hasLastPlanner = true;
      _lastPlannerCalledWait = calls.any(
        (c) => c is Map && c['name'] == 'swarm_wait',
      );
      if (calls.isNotEmpty && calls.last is Map) {
        _lastPlannerActivity = _describeToolCall(
          (calls.last as Map).cast<String, Object?>(),
        );
      } else {
        _lastPlannerActivity = null;
      }
    }

    final idx = (map['step_index'] as num?)?.toInt() ?? _totalStepsAdded;
    final time = map['created_at'] as String?;
    final model = map['model'] as String?;
    final inputTokens = (map['input_tokens'] as num?)?.toInt() ?? 0;
    final cacheReadTokens =
        (map['cache_read_tokens'] as num?)?.toInt() ??
        (map['cache_read_input_tokens'] as num?)?.toInt() ??
        0;
    final cacheWriteTokens =
        (map['cache_write_tokens'] as num?)?.toInt() ??
        (map['cache_creation_input_tokens'] as num?)?.toInt() ??
        0;
    final outputTokens = (map['output_tokens'] as num?)?.toInt() ?? 0;
    final reasoningTokens =
        (map['reasoning_tokens'] as num?)?.toInt() ??
        (map['thought_tokens'] as num?)?.toInt() ??
        0;

    switch (type) {
      case 'PLANNER_RESPONSE':
        _pendingTools.clear();
        final stepTotal =
            inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens;
        _totalTokens += stepTotal;
        if (status != 'ERROR' && stepTotal > 0) {
          _usageEntries.add(
            WorkerUsageEntry(
              stepIndex: idx,
              time: time,
              model: model,
              inputTokens: inputTokens,
              cacheReadTokens: cacheReadTokens,
              cacheWriteTokens: cacheWriteTokens,
              outputTokens: outputTokens,
              reasoningTokens: reasoningTokens,
            ),
          );
        }
        final thinking = (map['thinking'] as String?)?.trim() ?? '';
        if (thinking.isNotEmpty) {
          _appendStep(
            SwarmWorkerStep(
              index: idx,
              kind: 'thought',
              title: thinking.split('\n').first,
              detail: thinking,
              time: time,
              model: model,
            ),
          );
        }
        for (final (i, c) in calls.indexed) {
          if (c is! Map) continue;
          final step = _stepFromToolCall(
            c.cast<String, Object?>(),
            index: idx,
            time: time,
            model: model,
            // Attach turn token counts once on the first call of the batch.
            inputTokens: i == 0 ? inputTokens : 0,
            cacheReadTokens: i == 0 ? cacheReadTokens : 0,
            outputTokens: i == 0 ? outputTokens : 0,
          );
          _pendingTools.add(_steps.length);
          _appendStep(step);
        }
        if (map['content'] case final String text when text.trim().isNotEmpty) {
          final trimmedText = text.trim();
          _appendStep(
            SwarmWorkerStep(
              index: idx,
              kind: 'reply',
              title: trimmedText.split('\n').first,
              detail: trimmedText,
              time: time,
              model: model,
              inputTokens: calls.isEmpty ? inputTokens : 0,
              cacheReadTokens: calls.isEmpty ? cacheReadTokens : 0,
              outputTokens: calls.isEmpty ? outputTokens : 0,
            ),
          );
        }
      case 'ERROR_MESSAGE':
        _pendingTools.clear();
        _appendStep(
          SwarmWorkerStep(
            index: idx,
            kind: 'error',
            title: 'Execution error',
            detail: '${map['content'] ?? map['error'] ?? ''}',
            time: time,
            isError: true,
          ),
        );
      case 'GENERIC':
        final text = '${map['content'] ?? ''}'.trim();
        final targetIdx = _pendingTools.isNotEmpty
            ? _pendingTools.removeAt(0)
            : (_steps.isNotEmpty && _steps.last.kind == 'tool'
                  ? _steps.length - 1
                  : -1);
        if (targetIdx >= 0 && targetIdx < _steps.length && text.isNotEmpty) {
          _steps[targetIdx] = _applyGenericOutput(
            _steps[targetIdx],
            text,
            isError: status == 'ERROR',
          );
        }
    }
    _compactIfNeeded();
  }

  void _appendStep(SwarmWorkerStep step) {
    _steps.add(step);
    _totalStepsAdded++;
  }

  void _compactIfNeeded() {
    if (_steps.length <= _compactThreshold) return;
    var dropCount = _steps.length - maxRecentSteps;
    if (_pendingTools.isNotEmpty) {
      var minPending = _pendingTools.first;
      for (final p in _pendingTools) {
        if (p < minPending) minPending = p;
      }
      if (minPending < dropCount) dropCount = minPending;
    }
    if (dropCount <= 0) return;
    _steps.removeRange(0, dropCount);
    for (var i = 0; i < _pendingTools.length; i++) {
      _pendingTools[i] -= dropCount;
    }
  }

  /// Creates a lightweight snapshot copy so an unterminated trailing line can
  /// be evaluated without mutating the committed accumulator state.
  WorkerTranscriptAccumulator _clone() {
    final copy = WorkerTranscriptAccumulator()
      .._totalStepsAdded = _totalStepsAdded
      .._totalTokens = _totalTokens
      .._plannerSteps = _plannerSteps
      .._hasLastStep = _hasLastStep
      .._lastType = _lastType
      .._lastStatus = _lastStatus
      .._lastHasToolCalls = _lastHasToolCalls
      .._lastFailure = _lastFailure
      .._lastFailureIsQuota = _lastFailureIsQuota
      .._hasLastPlanner = _hasLastPlanner
      .._lastPlannerCalledWait = _lastPlannerCalledWait
      .._lastPlannerActivity = _lastPlannerActivity;
    copy._steps.addAll(_steps);
    copy._pendingTools.addAll(_pendingTools);
    copy._usageEntries.addAll(_usageEntries);
    return copy;
  }

  /// Builds a [MemberTranscriptSummary], optionally evaluating an uncommitted
  /// [trailingLine] (a complete JSON line without a trailing newline yet).
  MemberTranscriptSummary buildSummary({
    bool stale = false,
    String? trailingLine,
  }) {
    if (trailingLine != null && trailingLine.trim().isNotEmpty) {
      final copy = _clone()..addLine(trailingLine);
      return copy.buildSummary(stale: stale);
    }
    if (_steps.isEmpty || !_hasLastStep) {
      return const MemberTranscriptSummary();
    }

    var working = !stale;
    if (_lastFailure != null) {
      working = false;
    } else if (_lastType == 'PLANNER_RESPONSE' &&
        _lastStatus == 'DONE' &&
        !_lastHasToolCalls) {
      working = false;
    } else if (_hasLastPlanner &&
        _lastPlannerCalledWait &&
        _lastStatus == 'DONE') {
      working = false;
    }

    final activity = working ? _lastPlannerActivity : null;
    final recentSteps = _steps.length > maxRecentSteps
        ? List<SwarmWorkerStep>.unmodifiable(
            _steps.sublist(_steps.length - maxRecentSteps),
          )
        : List<SwarmWorkerStep>.unmodifiable(_steps);

    return MemberTranscriptSummary(
      stepsCount: _plannerSteps,
      isWorking: working,
      hasTranscript: true,
      stale: stale,
      currentActivity: activity,
      failure: _lastFailure,
      failureIsQuota: _lastFailureIsQuota,
      totalTokens: _totalTokens,
      steps: recentSteps,
    );
  }
}

SwarmWorkerStep _applyGenericOutput(
  SwarmWorkerStep prev,
  String text, {
  required bool isError,
}) {
  final cleaned = text
      .split('\n')
      .where(
        (l) => !l.startsWith('Created At: ') && !l.startsWith('Completed At: '),
      )
      .join('\n')
      .trim();
  final preview = cleaned.length > 1200
      ? '${cleaned.substring(0, 1200)}…'
      : cleaned;
  final keepPrevDetail =
      prev.toolName == 'post_message' || prev.toolName == 'send_message';
  return SwarmWorkerStep(
    index: prev.index,
    kind: prev.kind,
    title: prev.title,
    detail: keepPrevDetail || preview.isEmpty ? prev.detail : preview,
    time: prev.time,
    model: prev.model,
    toolName: prev.toolName,
    path: prev.path,
    target: prev.target,
    range: prev.range,
    isError: isError,
    inputTokens: prev.inputTokens,
    cacheReadTokens: prev.cacheReadTokens,
    outputTokens: prev.outputTokens,
  );
}

/// Parses a member's `transcript.jsonl` into live status + activity summary.
/// When [stale] is true, the member is never reported as still working.
MemberTranscriptSummary summarizeWorkerTranscript(
  String content, {
  bool stale = false,
}) {
  if (content.isEmpty) return const MemberTranscriptSummary();
  final acc = WorkerTranscriptAccumulator()..addContent(content);
  return acc.buildSummary(stale: stale);
}

String _unquoteArg(Object? v) {
  if (v == null) return '';
  final s = '$v'.trim();
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    try {
      final decoded = jsonDecode(s);
      if (decoded is String) return decoded;
    } on FormatException {
      // Fall through to simple strip.
    }
    return s.substring(1, s.length - 1);
  }
  return s;
}

String _describeToolCall(Map<String, Object?> call) {
  final name = '${call['name'] ?? ''}';
  final args = call['args'] is Map
      ? (call['args'] as Map).cast<String, Object?>()
      : const <String, Object?>{};

  if (args['toolSummary'] != null) {
    final s = _unquoteArg(args['toolSummary']);
    if (s.isNotEmpty) return s;
  }
  switch (name) {
    case 'read_file':
      final path = _unquoteArg(args['Path']);
      final base = path.split('/').last;
      return base.isEmpty ? 'Reading file' : 'Reading $base';
    case 'edit_file' || 'write_file':
      final path = _unquoteArg(args['Path']);
      final base = path.split('/').last;
      return base.isEmpty ? 'Editing file' : 'Editing $base';
    case 'run_command':
      final cmd = _unquoteArg(args['CommandLine']);
      return cmd.isEmpty ? 'Running command' : 'Running $cmd';
    case 'grep_search':
      final q = _unquoteArg(args['Query']);
      return q.isEmpty ? 'Searching code' : 'Searching $q';
    case 'find_by_name':
      final pat = _unquoteArg(args['Pattern']);
      return pat.isEmpty ? 'Finding files' : 'Finding $pat';
    case 'list_dir':
      final dir = _unquoteArg(args['DirectoryPath']);
      final base = dir.split('/').last;
      return base.isEmpty ? 'Listing directory' : 'Listing $base';
    case 'post_message':
      return 'Posting to board';
    case 'read_board':
      return 'Reading board';
    case 'swarm_wait':
      return 'Waiting on board';
    default:
      return name.isEmpty ? 'Working…' : name;
  }
}

SwarmWorkerStep _stepFromToolCall(
  Map<String, Object?> call, {
  required int index,
  String? time,
  String? model,
  int inputTokens = 0,
  int cacheReadTokens = 0,
  int outputTokens = 0,
}) {
  final name = '${call['name'] ?? ''}';
  final args = call['args'] is Map
      ? (call['args'] as Map).cast<String, Object?>()
      : const <String, Object?>{};
  final title = _describeToolCall(call);
  String? path;
  String? target;
  String? range;
  String? detail;

  switch (name) {
    case 'read_file':
      final rawPath = _unquoteArg(args['Path']);
      if (rawPath.isNotEmpty) {
        path = normalizeAcpPath(rawPath);
        target = path.split(_pathSepPattern).last;
      }
      final start = int.tryParse(_unquoteArg(args['StartLine']));
      final end = int.tryParse(_unquoteArg(args['EndLine']));
      if (start != null) {
        range = end != null && end >= start ? 'L$start-$end' : 'L$start';
      }
    case 'edit_file' || 'write_file':
      final rawPath = _unquoteArg(args['Path']);
      if (rawPath.isNotEmpty) {
        path = normalizeAcpPath(rawPath);
        target = path.split(_pathSepPattern).last;
      }
    case 'run_command':
      final cmd = _unquoteArg(args['CommandLine']);
      if (cmd.isNotEmpty) target = cmd;
    case 'grep_search':
      final q = _unquoteArg(args['Query']);
      final p = _unquoteArg(args['SearchPath']);
      if (p.isNotEmpty) path = normalizeAcpPath(p);
      target = q.isNotEmpty ? q : (path ?? p);
    case 'find_by_name':
      final pat = _unquoteArg(args['Pattern']);
      final dir = _unquoteArg(args['SearchDirectory']);
      if (dir.isNotEmpty) path = normalizeAcpPath(dir);
      target = pat.isNotEmpty ? pat : (path ?? dir);
    case 'list_dir':
      final dir = _unquoteArg(args['DirectoryPath']);
      if (dir.isNotEmpty) {
        path = normalizeAcpPath(dir);
        target = path.split(_pathSepPattern).last;
      }
    case 'post_message' || 'send_message':
      final msg = _unquoteArg(args['text'] ?? args['Message']);
      if (msg.isNotEmpty) {
        target = msg.split('\n').first.trim();
        detail = msg;
      }
  }

  return SwarmWorkerStep(
    index: index,
    kind: 'tool',
    title: title,
    detail: detail,
    time: time,
    model: model,
    toolName: name.isEmpty ? null : name,
    path: path,
    target: target,
    range: range,
    inputTokens: inputTokens,
    cacheReadTokens: cacheReadTokens,
    outputTokens: outputTokens,
  );
}

/// Parses a member's `transcript.jsonl` into native UI steps (thoughts,
/// individual tool calls paired with their outputs, replies, and errors).
List<SwarmWorkerStep> parseWorkerTranscriptSteps(String content) {
  final result = <SwarmWorkerStep>[];
  final pendingTools = <int>[];
  for (final line in const LineSplitter().convert(content)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) continue;
      final map = decoded.cast<String, Object?>();
      final idx = (map['step_index'] as num?)?.toInt() ?? result.length;
      final type = '${map['type'] ?? ''}';
      final time = map['created_at'] as String?;
      final model = map['model'] as String?;
      final inputTokens = (map['input_tokens'] as num?)?.toInt() ?? 0;
      final cacheReadTokens =
          (map['cache_read_tokens'] as num?)?.toInt() ??
          (map['cache_read_input_tokens'] as num?)?.toInt() ??
          0;
      final outputTokens = (map['output_tokens'] as num?)?.toInt() ?? 0;
      switch (type) {
        case 'PLANNER_RESPONSE':
          pendingTools.clear();
          final thinking = (map['thinking'] as String?)?.trim() ?? '';
          if (thinking.isNotEmpty) {
            result.add(
              SwarmWorkerStep(
                index: idx,
                kind: 'thought',
                title: thinking.split('\n').first,
                detail: thinking,
                time: time,
                model: model,
              ),
            );
          }
          final calls = map['tool_calls'] as List? ?? const [];
          for (final (i, c) in calls.indexed) {
            if (c is! Map) continue;
            final step = _stepFromToolCall(
              c.cast<String, Object?>(),
              index: idx,
              time: time,
              model: model,
              // Attach turn token counts once on the first call of the batch.
              inputTokens: i == 0 ? inputTokens : 0,
              cacheReadTokens: i == 0 ? cacheReadTokens : 0,
              outputTokens: i == 0 ? outputTokens : 0,
            );
            pendingTools.add(result.length);
            result.add(step);
          }
          if (map['content'] case final String text
              when text.trim().isNotEmpty) {
            result.add(
              SwarmWorkerStep(
                index: idx,
                kind: 'reply',
                title: text.trim().split('\n').first,
                detail: text.trim(),
                time: time,
                model: model,
                inputTokens: calls.isEmpty ? inputTokens : 0,
                cacheReadTokens: calls.isEmpty ? cacheReadTokens : 0,
                outputTokens: calls.isEmpty ? outputTokens : 0,
              ),
            );
          }
        case 'ERROR_MESSAGE':
          pendingTools.clear();
          result.add(
            SwarmWorkerStep(
              index: idx,
              kind: 'error',
              title: 'Execution error',
              detail: '${map['content'] ?? map['error'] ?? ''}',
              time: time,
              isError: true,
            ),
          );
        case 'GENERIC':
          final text = '${map['content'] ?? ''}'.trim();
          final targetIdx = pendingTools.isNotEmpty
              ? pendingTools.removeAt(0)
              : (result.isNotEmpty && result.last.kind == 'tool'
                    ? result.length - 1
                    : -1);
          if (targetIdx >= 0 && text.isNotEmpty) {
            result[targetIdx] = _applyGenericOutput(
              result[targetIdx],
              text,
              isError: map['status'] == 'ERROR',
            );
          }
      }
    } on FormatException {
      // Ignore partial line.
    }
  }
  return result;
}

/// Incremental parser & state holder for append-only `board.jsonl`.
class SwarmBoardAccumulator {
  final List<SwarmMessage> messages = [];
  final Map<String, int> postCount = {};
  final Map<String, int> lastPostSeq = {};
  final Map<String, String> lastPostTime = {};
  final Map<String, String> briefs = {};
  final Map<String, ({String? topic, bool archived, int count})> channelMap =
      {};

  void reset() {
    messages.clear();
    postCount.clear();
    lastPostSeq.clear();
    lastPostTime.clear();
    briefs.clear();
    channelMap.clear();
  }

  void addContent(String content, RosterMentionIndex mentionIndex) {
    if (content.isEmpty) return;
    for (final line in const LineSplitter().convert(content)) {
      addLine(line, mentionIndex);
    }
  }

  void addLine(String line, RosterMentionIndex mentionIndex) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    try {
      final raw = jsonDecode(trimmed);
      if (raw is! Map) return;
      final map = raw.cast<String, Object?>();
      final seq = (map['seq'] as num?)?.toInt() ?? (messages.length + 1);
      final agent = '${map['agent'] ?? ''}';
      final text = '${map['text'] ?? ''}';
      final time = map['time'] as String?;
      final kind = map['kind'] as String?;
      final channel = '${map['channel'] ?? 'main'}';
      final refs = mentionIndex.parse(text);
      final msg = SwarmMessage(
        seq: seq,
        agent: agent,
        text: text,
        time: time,
        timestamp: parseBoardTime(time),
        kind: kind,
        channel: channel,
        mentions: refs.mentions,
        channelMentions: refs.channels,
        isAll: refs.isAll,
      );
      messages.add(msg);
      postCount[agent] = (postCount[agent] ?? 0) + 1;
      lastPostSeq[agent] = seq;
      if (time != null) lastPostTime[agent] = time;
      if (kind == 'brief' && refs.mentions.isNotEmpty) {
        for (final target in refs.mentions) {
          briefs.putIfAbsent(target, () => text);
        }
      }
      final prev = channelMap[channel];
      channelMap[channel] = (
        topic: prev?.topic,
        archived: prev?.archived ?? false,
        count: (prev?.count ?? 0) + 1,
      );
    } on FormatException {
      // Ignore incomplete line.
    }
  }

  SwarmBoardAccumulator cloneWithTrailingLine(
    String? trailingLine,
    RosterMentionIndex mentionIndex,
  ) {
    if (trailingLine == null || trailingLine.trim().isEmpty) return this;
    final copy = SwarmBoardAccumulator();
    copy.messages.addAll(messages);
    copy.postCount.addAll(postCount);
    copy.lastPostSeq.addAll(lastPostSeq);
    copy.lastPostTime.addAll(lastPostTime);
    copy.briefs.addAll(briefs);
    copy.channelMap.addAll(channelMap);
    copy.addLine(trailingLine, mentionIndex);
    return copy;
  }

  List<SwarmChannel> buildChannels() =>
      [
        for (final MapEntry(:key, :value) in channelMap.entries)
          SwarmChannel(
            name: key,
            topic: value.topic,
            archived: value.archived,
            postCount: value.count,
          ),
      ]..sort((a, b) {
        if (a.name == 'main') return -1;
        if (b.name == 'main') return 1;
        return a.name.compareTo(b.name);
      });
}

/// Builds a [SwarmSnapshot] from already-parsed components (used by
/// [SwarmWatcher] to avoid re-decoding unchanged files).
SwarmSnapshot buildSwarmSnapshotFromParsed({
  required String swarmId,
  required String title,
  required Map<String, Object?> rawRoster,
  required SwarmBoardAccumulator board,
  String? brainDir,
  SwarmPlan? plan,
  SwarmOverviewData? overview,
  Map<String, MemberTranscriptSummary> transcripts = const {},
  Set<String> stoppedMembers = const {},
  bool allowUnwrittenWorking = true,
}) {
  final messages = List<SwarmMessage>.unmodifiable(board.messages);
  final headSeq = messages.isEmpty ? 0 : messages.last.seq;

  // Build sorted member list: active first, then waiting, stopped, killed;
  // coordinator first within its state group, then alphabetical.
  final members = <SwarmMember>[];
  for (final MapEntry(:key, :value) in rawRoster.entries) {
    if (value is! Map) continue;
    final m = value.cast<String, Object?>();
    final convId = '${m['conversation_id'] ?? ''}';
    final killed = m['killed'] == true || m['phase'] == 'KILLED';
    final role = SwarmMemberRole.parse(m['role'] as String?, key);
    final summary = transcripts[convId];
    final stoppedByUser = stoppedMembers.contains(key);
    final SwarmMemberStatus status;
    if (killed) {
      status = SwarmMemberStatus.killed;
    } else if (stoppedByUser) {
      status = SwarmMemberStatus.stopped;
    } else if (summary != null && summary.hasTranscript) {
      status = summary.isWorking
          ? SwarmMemberStatus.working
          : summary.stale
          ? SwarmMemberStatus.stopped
          : SwarmMemberStatus.waiting;
    } else {
      final wake = m['wake_mode'] as String?;
      final phase = m['phase'] as String?;
      if (allowUnwrittenWorking && wake == 'working') {
        status = SwarmMemberStatus.working;
      } else if (wake == 'mentions' || wake == 'any' || wake == 'anything') {
        status = SwarmMemberStatus.waiting;
      } else if (allowUnwrittenWorking && phase == 'RUNNING') {
        status = SwarmMemberStatus.working;
      } else {
        status = SwarmMemberStatus.stopped;
      }
    }
    final lastRead = (m['last_read_seq'] as num?)?.toInt() ?? 0;
    final unread = killed ? 0 : (headSeq - lastRead).clamp(0, headSeq);
    final model =
        (m['applied_model'] ?? m['model'] ?? m['desired_model']) as String?;
    members.add(
      SwarmMember(
        name: key,
        conversationId: convId,
        role: role,
        status: status,
        model: model,
        workspaceMode: m['workspace_mode'] as String? ?? 'inherit',
        channels: [for (final c in m['channels'] as List? ?? const []) '$c'],
        wakeMode: m['wake_mode'] as String?,
        waitSince: (m['wait_since'] as num?)?.toInt() ?? 0,
        lastReadSeq: lastRead,
        postsCount: board.postCount[key] ?? 0,
        unreadCount: unread,
        stepsCount: summary?.stepsCount ?? 0,
        currentActivity: status == SwarmMemberStatus.working
            ? summary?.currentActivity
            : null,
        lastPostSeq: board.lastPostSeq[key],
        lastPostTime: board.lastPostTime[key],
        failure: summary?.failure,
        failureIsQuota: summary?.failureIsQuota ?? false,
        brief: board.briefs[key],
        totalTokens: summary?.totalTokens ?? 0,
        steps: summary?.steps ?? const [],
      ),
    );
  }

  int statusRank(SwarmMemberStatus s) => switch (s) {
    SwarmMemberStatus.working => 0,
    SwarmMemberStatus.waiting => 1,
    SwarmMemberStatus.stopped => 2,
    SwarmMemberStatus.killed => 3,
  };
  members.sort((a, b) {
    final sr = statusRank(a.status).compareTo(statusRank(b.status));
    if (sr != 0) return sr;
    if (a.role == SwarmMemberRole.coordinator) return -1;
    if (b.role == SwarmMemberRole.coordinator) return 1;
    if (a.role.isAuxiliary != b.role.isAuxiliary) {
      return a.role.isAuxiliary ? 1 : -1;
    }
    return a.name.compareTo(b.name);
  });

  return SwarmSnapshot(
    swarmId: swarmId,
    title: title.isEmpty ? (plan?.goalTitle ?? 'Swarm') : title,
    brainDir: brainDir,
    members: members,
    messages: messages,
    channels: board.buildChannels(),
    edges: computeSwarmEdges(messages, members),
    plan: plan,
    overview: overview,
    updatedAt: DateTime.now(),
  );
}

/// Builds a [SwarmSnapshot] from raw file strings on disk (`members.json`,
/// `board.jsonl`, optional `plan.json` and `view.json`, plus per-member
/// transcript summaries).
SwarmSnapshot? buildSwarmSnapshot({
  required String swarmId,
  required String membersJson,
  required String boardJsonl,
  String? brainDir,
  String? planJson,
  String? viewJson,
  Map<String, MemberTranscriptSummary> transcripts = const {},
  Set<String> stoppedMembers = const {},
  bool allowUnwrittenWorking = true,
}) {
  Map<String, Object?> parsedMembers;
  try {
    final raw = jsonDecode(membersJson);
    if (raw is! Map) return null;
    parsedMembers = raw.cast<String, Object?>();
  } on FormatException {
    return null;
  }

  final title = '${parsedMembers['title'] ?? ''}'.trim();
  final rawRoster = (parsedMembers['members'] as Map? ?? const {})
      .cast<String, Object?>();
  final mentionIndex = RosterMentionIndex(rawRoster.keys.toSet());
  final board = SwarmBoardAccumulator()..addContent(boardJsonl, mentionIndex);

  SwarmPlan? plan;
  if (planJson != null && planJson.trim().isNotEmpty) {
    try {
      if (jsonDecode(planJson) case final Map p) {
        plan = SwarmPlan.fromJson(p.cast<String, Object?>());
      }
    } on FormatException {
      // Ignore half-written plan.json.
    }
  }

  SwarmOverviewData? overview;
  if (viewJson != null && viewJson.trim().isNotEmpty) {
    try {
      if (jsonDecode(viewJson) case final Map v) {
        overview = SwarmOverviewData.fromJson(v.cast<String, Object?>());
      }
    } on FormatException {
      // Ignore half-written view.json.
    }
  }

  return buildSwarmSnapshotFromParsed(
    swarmId: swarmId,
    title: title,
    rawRoster: rawRoster,
    board: board,
    brainDir: brainDir,
    plan: plan,
    overview: overview,
    transcripts: transcripts,
    stoppedMembers: stoppedMembers,
    allowUnwrittenWorking: allowUnwrittenWorking,
  );
}
