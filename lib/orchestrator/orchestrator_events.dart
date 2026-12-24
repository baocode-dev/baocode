import 'package:flutter/foundation.dart';

import 'orchestrator_mode.dart';

/// Clickable file path reference with optional diff line stats (`+add -del`).
@immutable
class OrchestratorFileRef {
  const OrchestratorFileRef({
    required this.path,
    this.added = 0,
    this.removed = 0,
  });

  final String path;
  final int added;
  final int removed;

  /// Compact diff stat such as `"+118 -9"` or `"+76"`, or empty when zero.
  String get statLabel {
    if (added == 0 && removed == 0) return '';
    if (removed == 0) return '+$added';
    return '+$added -$removed';
  }

  Map<String, Object?> toJson() => {
    'path': path,
    if (added != 0) 'added': added,
    if (removed != 0) 'removed': removed,
  };

  factory OrchestratorFileRef.fromJson(Object? raw) {
    if (raw is String) {
      return OrchestratorFileRef(path: raw.trim());
    }
    if (raw is Map) {
      return OrchestratorFileRef(
        path: '${raw['path'] ?? ''}'.trim(),
        added: (raw['added'] as num?)?.toInt() ?? 0,
        removed: (raw['removed'] as num?)?.toInt() ?? 0,
      );
    }
    return const OrchestratorFileRef(path: '');
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorFileRef &&
      other.path == path &&
      other.added == added &&
      other.removed == removed;

  @override
  int get hashCode => Object.hash(path, added, removed);
}

/// One assigned role row in an opening [OrchestratorContract].
@immutable
class OrchestratorContractEntry {
  const OrchestratorContractEntry({
    required this.memberId,
    required this.roleName,
    required this.scopeSummary,
    required this.filesOwned,
    required this.agentLabel,
    required this.model,
    this.stage = OrchestratorRoleStage.build,
    this.permission = OrchestratorRolePermission.write,
  });

  final String memberId;
  final String roleName;
  final String scopeSummary;
  final List<String> filesOwned;
  final String agentLabel;
  final String model;
  final OrchestratorRoleStage stage;
  final OrchestratorRolePermission permission;

  Map<String, Object?> toJson() => {
    'memberId': memberId,
    'roleName': roleName,
    'scopeSummary': scopeSummary,
    'filesOwned': filesOwned,
    'agentLabel': agentLabel,
    'model': model,
    'stage': stage.id,
    'permission': permission.id,
  };

  factory OrchestratorContractEntry.fromJson(Map<Object?, Object?> json) =>
      OrchestratorContractEntry(
        memberId: '${json['memberId'] ?? json['id'] ?? ''}'.trim(),
        roleName: '${json['roleName'] ?? json['role'] ?? ''}'.trim(),
        scopeSummary: '${json['scopeSummary'] ?? json['scope'] ?? ''}'.trim(),
        filesOwned: [
          for (final item in (json['filesOwned'] ?? json['files_owned']) as List? ?? const [])
            if (item is String && item.trim().isNotEmpty) item.trim(),
        ],
        agentLabel: '${json['agentLabel'] ?? json['agent'] ?? ''}'.trim(),
        model: '${json['model'] ?? ''}'.trim(),
        stage: OrchestratorRoleStage.parse(json['stage']),
        permission: OrchestratorRolePermission.parse(json['permission']),
      );

  @override
  bool operator ==(Object other) =>
      other is OrchestratorContractEntry &&
      other.memberId == memberId &&
      other.roleName == roleName &&
      other.scopeSummary == scopeSummary &&
      listEquals(other.filesOwned, filesOwned) &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.stage == stage &&
      other.permission == permission;

  @override
  int get hashCode => Object.hash(
    memberId,
    roleName,
    scopeSummary,
    Object.hashAll(filesOwned),
    agentLabel,
    model,
    stage,
    permission,
  );
}

/// Opening split contract posted by the coordinator at kickoff.
@immutable
class OrchestratorContract {
  const OrchestratorContract({
    required this.id,
    required this.modeName,
    required this.title,
    required this.coordinatorLabel,
    required this.entries,
    required this.createdAt,
  });

  final String id;
  final String modeName;
  final String title;
  final String coordinatorLabel;
  final List<OrchestratorContractEntry> entries;
  final DateTime createdAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'modeName': modeName,
    'title': title,
    'coordinatorLabel': coordinatorLabel,
    'entries': [for (final entry in entries) entry.toJson()],
    'createdAt': createdAt.toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorContract &&
      other.id == id &&
      other.modeName == modeName &&
      other.title == title &&
      other.coordinatorLabel == coordinatorLabel &&
      listEquals(other.entries, entries) &&
      other.createdAt == createdAt;

  @override
  int get hashCode => Object.hash(
    id,
    modeName,
    title,
    coordinatorLabel,
    Object.hashAll(entries),
    createdAt,
  );
}

/// Structured message kinds on the shared orchestration board.
enum OrchestratorBoardPostKind {
  align('align'),
  reply('reply'),
  handoff('handoff'),
  reviewReject('review_reject'),
  reviewPass('review_pass'),
  blocker('blocker'),
  decision('decision'),
  done('done');

  const OrchestratorBoardPostKind(this.id);

  final String id;

  static OrchestratorBoardPostKind parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final kind in values) {
      if (kind.id == value || kind.name.toLowerCase() == value) return kind;
    }
    return align;
  }
}

/// One structured peer-to-peer message on the shared orchestration board.
@immutable
class OrchestratorBoardPost {
  const OrchestratorBoardPost({
    required this.seq,
    required this.from,
    required this.fromAgent,
    required this.fromModel,
    required this.to,
    required this.kind,
    required this.body,
    this.files = const [],
    this.refs = const [],
    required this.timestamp,
    this.fromMemberId,
    this.fallbackNote,
  });

  /// Monotonic 1-based sequence number (`#1`, `#2`, ...).
  final int seq;
  final String from;
  final String fromAgent;
  final String fromModel;

  /// Target role/member name, `'指挥官'`, `'all'`, or `'你'`.
  final String to;
  final OrchestratorBoardPostKind kind;
  final String body;
  final List<OrchestratorFileRef> files;

  /// Referenced earlier board post sequence numbers.
  final List<int> refs;
  final DateTime timestamp;
  final String? fromMemberId;

  /// Optional badge note after failover, e.g. `"替补接力 · claude-sonnet-4-6"`.
  final String? fallbackNote;

  Map<String, Object?> toJson() => {
    'seq': seq,
    'from': from,
    'fromAgent': fromAgent,
    'fromModel': fromModel,
    'to': to,
    'kind': kind.id,
    'body': body,
    if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
    if (refs.isNotEmpty) 'refs': refs,
    'timestamp': timestamp.toIso8601String(),
    if (fromMemberId != null) 'fromMemberId': fromMemberId,
    if (fallbackNote != null) 'fallbackNote': fallbackNote,
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorBoardPost &&
      other.seq == seq &&
      other.from == from &&
      other.fromAgent == fromAgent &&
      other.fromModel == fromModel &&
      other.to == to &&
      other.kind == kind &&
      other.body == body &&
      listEquals(other.files, files) &&
      listEquals(other.refs, refs) &&
      other.timestamp == timestamp &&
      other.fromMemberId == fromMemberId &&
      other.fallbackNote == fallbackNote;

  @override
  int get hashCode => Object.hash(
    seq,
    from,
    fromAgent,
    fromModel,
    to,
    kind,
    body,
    Object.hashAll(files),
    Object.hashAll(refs),
    timestamp,
    fromMemberId,
    fallbackNote,
  );
}

/// Execution status of a spawned team member.
enum OrchestratorMemberStatus {
  idle('idle'),
  working('working'),
  waiting('waiting'),
  blocked('blocked'),
  rateLimited('rate_limited'),
  done('done'),
  failed('failed'),
  killed('killed');

  const OrchestratorMemberStatus(this.id);

  final String id;

  bool get isTerminal => this == done || this == killed;

  static OrchestratorMemberStatus parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    for (final status in values) {
      if (status.id == value || status.name.toLowerCase() == value) {
        return status;
      }
    }
    return idle;
  }
}

/// One compact tool trace line shown when a member's live activity row expands.
@immutable
class OrchestratorTraceEntry {
  const OrchestratorTraceEntry({
    required this.kind,
    required this.detail,
    required this.timestamp,
  });

  /// Short verb such as `'read'`, `'edit'`, `'run'`, `'wait'`, `'post'`.
  final String kind;
  final String detail;
  final DateTime timestamp;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'detail': detail,
    'timestamp': timestamp.toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorTraceEntry &&
      other.kind == kind &&
      other.detail == detail &&
      other.timestamp == timestamp;

  @override
  int get hashCode => Object.hash(kind, detail, timestamp);
}

/// Live snapshot of one active orchestration member.
@immutable
class OrchestratorMemberState {
  const OrchestratorMemberState({
    required this.id,
    required this.name,
    required this.role,
    required this.agentId,
    required this.agentLabel,
    required this.model,
    this.status = OrchestratorMemberStatus.idle,
    this.currentActivity = '',
    this.editedFilesCount = 0,
    this.elapsed = Duration.zero,
    this.traces = const [],
    this.filesOwned = const [],
    this.permission = OrchestratorRolePermission.write,
    this.stage = OrchestratorRoleStage.build,
    this.worktreePath,
    this.worktreeBranch,
    this.hasUnmergedCommits = false,
    this.fallback,
    this.failedOverFrom,
    this.rejectCount = 0,
    this.threadId,
    this.brief = '',
    this.startedAt,
  });

  final String id;
  final String name;
  final String role;
  final String agentId;
  final String agentLabel;
  final String model;
  final OrchestratorMemberStatus status;
  final String currentActivity;
  final int editedFilesCount;
  final Duration elapsed;
  final List<OrchestratorTraceEntry> traces;
  final List<String> filesOwned;
  final OrchestratorRolePermission permission;
  final OrchestratorRoleStage stage;
  final String? worktreePath;
  final String? worktreeBranch;
  final bool hasUnmergedCommits;
  final OrchestratorFallback? fallback;

  /// Original model id before auto-heal failover, if a failover occurred.
  final String? failedOverFrom;
  final int rejectCount;
  final String? threadId;
  final String brief;
  final DateTime? startedAt;

  /// Convenience alias for [agentLabel].
  String get agent => agentLabel;

  /// Whether this member holds active write locks on [filesOwned].
  bool get holdsWriteLock =>
      permission != OrchestratorRolePermission.readOnly &&
      filesOwned.isNotEmpty &&
      status != OrchestratorMemberStatus.done &&
      status != OrchestratorMemberStatus.killed;

  OrchestratorMemberState copyWith({
    String? name,
    String? role,
    String? agentId,
    String? agentLabel,
    String? model,
    OrchestratorMemberStatus? status,
    String? currentActivity,
    int? editedFilesCount,
    Duration? elapsed,
    List<OrchestratorTraceEntry>? traces,
    List<String>? filesOwned,
    OrchestratorRolePermission? permission,
    OrchestratorRoleStage? stage,
    String? worktreePath,
    String? worktreeBranch,
    bool? hasUnmergedCommits,
    OrchestratorFallback? fallback,
    String? failedOverFrom,
    int? rejectCount,
    String? threadId,
    String? brief,
    DateTime? startedAt,
  }) => OrchestratorMemberState(
    id: id,
    name: name ?? this.name,
    role: role ?? this.role,
    agentId: agentId ?? this.agentId,
    agentLabel: agentLabel ?? this.agentLabel,
    model: model ?? this.model,
    status: status ?? this.status,
    currentActivity: currentActivity ?? this.currentActivity,
    editedFilesCount: editedFilesCount ?? this.editedFilesCount,
    elapsed: elapsed ?? this.elapsed,
    traces: traces ?? this.traces,
    filesOwned: filesOwned ?? this.filesOwned,
    permission: permission ?? this.permission,
    stage: stage ?? this.stage,
    worktreePath: worktreePath ?? this.worktreePath,
    worktreeBranch: worktreeBranch ?? this.worktreeBranch,
    hasUnmergedCommits: hasUnmergedCommits ?? this.hasUnmergedCommits,
    fallback: fallback ?? this.fallback,
    failedOverFrom: failedOverFrom ?? this.failedOverFrom,
    rejectCount: rejectCount ?? this.rejectCount,
    threadId: threadId ?? this.threadId,
    brief: brief ?? this.brief,
    startedAt: startedAt ?? this.startedAt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'role': role,
    'agentId': agentId,
    'agent': agentLabel,
    'model': model,
    'status': status.id,
    'currentActivity': currentActivity,
    'editedFilesCount': editedFilesCount,
    'elapsedSeconds': elapsed.inSeconds,
    'filesOwned': filesOwned,
    'permission': permission.id,
    'stage': stage.id,
    if (worktreePath != null) 'worktreePath': worktreePath,
    if (worktreeBranch != null) 'worktreeBranch': worktreeBranch,
    if (hasUnmergedCommits) 'hasUnmergedCommits': true,
    if (fallback != null) 'fallback': fallback!.toJson(),
    if (failedOverFrom != null) 'failedOverFrom': failedOverFrom,
    if (rejectCount > 0) 'rejectCount': rejectCount,
    if (threadId != null) 'threadId': threadId,
    'traces': [for (final t in traces) t.toJson()],
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorMemberState &&
      other.id == id &&
      other.name == name &&
      other.role == role &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.status == status &&
      other.currentActivity == currentActivity &&
      other.editedFilesCount == editedFilesCount &&
      other.elapsed == elapsed &&
      listEquals(other.traces, traces) &&
      listEquals(other.filesOwned, filesOwned) &&
      other.permission == permission &&
      other.stage == stage &&
      other.worktreePath == worktreePath &&
      other.worktreeBranch == worktreeBranch &&
      other.hasUnmergedCommits == hasUnmergedCommits &&
      other.fallback == fallback &&
      other.failedOverFrom == failedOverFrom &&
      other.rejectCount == rejectCount &&
      other.threadId == threadId &&
      other.brief == brief &&
      other.startedAt == startedAt;

  @override
  int get hashCode => Object.hashAll([
    id,
    name,
    role,
    agentId,
    agentLabel,
    model,
    status,
    currentActivity,
    editedFilesCount,
    elapsed,
    Object.hashAll(traces),
    Object.hashAll(filesOwned),
    permission,
    stage,
    worktreePath,
    worktreeBranch,
    hasUnmergedCommits,
    fallback,
    failedOverFrom,
    rejectCount,
    threadId,
    brief,
    startedAt,
  ]);
}

/// Emitted when the 0-token host watchdog detects rate-limit/quota exhaustion
/// and hands a member's worktree over to its configured fallback model.
@immutable
class OrchestratorAutoHealEvent {
  const OrchestratorAutoHealEvent({
    required this.id,
    required this.memberId,
    required this.memberName,
    required this.fromAgent,
    required this.fromModel,
    required this.toAgent,
    required this.toModel,
    required this.reason,
    required this.timestamp,
    this.worktreeBranch,
    this.contextRefs = const [],
  });

  final String id;
  final String memberId;
  final String memberName;
  final String fromAgent;
  final String fromModel;
  final String toAgent;
  final String toModel;
  final String reason;
  final DateTime timestamp;
  final String? worktreeBranch;
  final List<int> contextRefs;

  Map<String, Object?> toJson() => {
    'id': id,
    'memberId': memberId,
    'memberName': memberName,
    'fromAgent': fromAgent,
    'fromModel': fromModel,
    'toAgent': toAgent,
    'toModel': toModel,
    'reason': reason,
    'timestamp': timestamp.toIso8601String(),
    if (worktreeBranch != null) 'worktreeBranch': worktreeBranch,
    if (contextRefs.isNotEmpty) 'contextRefs': contextRefs,
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorAutoHealEvent &&
      other.id == id &&
      other.memberId == memberId &&
      other.memberName == memberName &&
      other.fromAgent == fromAgent &&
      other.fromModel == fromModel &&
      other.toAgent == toAgent &&
      other.toModel == toModel &&
      other.reason == reason &&
      other.timestamp == timestamp &&
      other.worktreeBranch == worktreeBranch &&
      listEquals(other.contextRefs, contextRefs);

  @override
  int get hashCode => Object.hash(
    id,
    memberId,
    memberName,
    fromAgent,
    fromModel,
    toAgent,
    toModel,
    reason,
    timestamp,
    worktreeBranch,
    Object.hashAll(contextRefs),
  );
}

/// One quick-pick option on an [OrchestratorDecisionRequest] card.
@immutable
class OrchestratorDecisionOption {
  const OrchestratorDecisionOption({
    required this.id,
    required this.label,
    this.recommended = false,
    this.description,
  });

  final String id;
  final String label;
  final bool recommended;
  final String? description;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    if (recommended) 'recommended': true,
    if (description != null) 'description': description,
  };

  factory OrchestratorDecisionOption.fromJson(
    Object? raw, {
    int fallbackIndex = 0,
  }) {
    if (raw is String) {
      return OrchestratorDecisionOption(
        id: 'opt_${fallbackIndex + 1}',
        label: raw.trim(),
      );
    }
    if (raw is Map) {
      final rawId = '${raw['id'] ?? ''}'.trim();
      final label = '${raw['label'] ?? raw['text'] ?? ''}'.trim();
      return OrchestratorDecisionOption(
        id: rawId.isEmpty ? 'opt_${fallbackIndex + 1}' : rawId,
        label: label,
        recommended: raw['recommended'] == true,
        description: raw['description'] is String
            ? (raw['description'] as String).trim()
            : null,
      );
    }
    return OrchestratorDecisionOption(
      id: 'opt_${fallbackIndex + 1}',
      label: '$raw',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorDecisionOption &&
      other.id == id &&
      other.label == label &&
      other.recommended == recommended &&
      other.description == description;

  @override
  int get hashCode => Object.hash(id, label, recommended, description);
}

/// Interactive human decision card surfaced when the team hits a product
/// ambiguity or exceeds `maxRejects`.
@immutable
class OrchestratorDecisionRequest {
  const OrchestratorDecisionRequest({
    required this.id,
    required this.title,
    required this.topic,
    required this.question,
    required this.options,
    required this.requestedBy,
    required this.timestamp,
    this.waitingMembers = const [],
    this.resolvedOptionId,
    this.resolvedAnswer,
    this.resolvedAt,
    this.customMentionTarget,
  });

  final String id;
  final String title;
  final String topic;
  final String question;
  final List<OrchestratorDecisionOption> options;
  final String requestedBy;
  final DateTime timestamp;
  final List<String> waitingMembers;
  final String? resolvedOptionId;
  final String? resolvedAnswer;
  final DateTime? resolvedAt;
  final String? customMentionTarget;

  bool get isResolved =>
      resolvedAnswer != null && resolvedAnswer!.trim().isNotEmpty;

  OrchestratorDecisionRequest copyWith({
    String? resolvedOptionId,
    String? resolvedAnswer,
    DateTime? resolvedAt,
  }) => OrchestratorDecisionRequest(
    id: id,
    title: title,
    topic: topic,
    question: question,
    options: options,
    requestedBy: requestedBy,
    timestamp: timestamp,
    waitingMembers: waitingMembers,
    resolvedOptionId: resolvedOptionId ?? this.resolvedOptionId,
    resolvedAnswer: resolvedAnswer ?? this.resolvedAnswer,
    resolvedAt: resolvedAt ?? this.resolvedAt,
    customMentionTarget: customMentionTarget,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'topic': topic,
    'question': question,
    'options': [for (final opt in options) opt.toJson()],
    'requestedBy': requestedBy,
    'timestamp': timestamp.toIso8601String(),
    if (waitingMembers.isNotEmpty) 'waitingMembers': waitingMembers,
    if (resolvedOptionId != null) 'resolvedOptionId': resolvedOptionId,
    if (resolvedAnswer != null) 'resolvedAnswer': resolvedAnswer,
    if (resolvedAt != null) 'resolvedAt': resolvedAt!.toIso8601String(),
    if (customMentionTarget != null) 'customMentionTarget': customMentionTarget,
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorDecisionRequest &&
      other.id == id &&
      other.title == title &&
      other.topic == topic &&
      other.question == question &&
      listEquals(other.options, options) &&
      other.requestedBy == requestedBy &&
      other.timestamp == timestamp &&
      listEquals(other.waitingMembers, waitingMembers) &&
      other.resolvedOptionId == resolvedOptionId &&
      other.resolvedAnswer == resolvedAnswer &&
      other.resolvedAt == resolvedAt &&
      other.customMentionTarget == customMentionTarget;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    topic,
    question,
    Object.hashAll(options),
    requestedBy,
    timestamp,
    Object.hashAll(waitingMembers),
    resolvedOptionId,
    resolvedAnswer,
    resolvedAt,
    customMentionTarget,
  );
}

/// One role's execution summary line in an [OrchestratorDeliverySummary].
@immutable
class OrchestratorRoleLedgerEntry {
  const OrchestratorRoleLedgerEntry({
    required this.memberName,
    required this.modelSummary,
    required this.duration,
  });

  final String memberName;
  final String modelSummary;
  final Duration duration;

  Map<String, Object?> toJson() => {
    'memberName': memberName,
    'modelSummary': modelSummary,
    'durationSeconds': duration.inSeconds,
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorRoleLedgerEntry &&
      other.memberName == memberName &&
      other.modelSummary == modelSummary &&
      other.duration == duration;

  @override
  int get hashCode => Object.hash(memberName, modelSummary, duration);
}

/// Final merged delivery summary and per-role ledger card.
@immutable
class OrchestratorDeliverySummary {
  const OrchestratorDeliverySummary({
    required this.id,
    required this.headline,
    required this.highlights,
    required this.files,
    required this.ledger,
    required this.timestamp,
    this.testsPassed,
    this.testsTotal,
    this.branchesCleaned = true,
  });

  final String id;
  final String headline;
  final List<String> highlights;
  final List<OrchestratorFileRef> files;
  final List<OrchestratorRoleLedgerEntry> ledger;
  final DateTime timestamp;
  final int? testsPassed;
  final int? testsTotal;
  final bool branchesCleaned;

  Map<String, Object?> toJson() => {
    'id': id,
    'headline': headline,
    'highlights': highlights,
    'files': [for (final f in files) f.toJson()],
    'ledger': [for (final l in ledger) l.toJson()],
    'timestamp': timestamp.toIso8601String(),
    if (testsPassed != null) 'testsPassed': testsPassed,
    if (testsTotal != null) 'testsTotal': testsTotal,
    'branchesCleaned': branchesCleaned,
  };

  @override
  bool operator ==(Object other) =>
      other is OrchestratorDeliverySummary &&
      other.id == id &&
      other.headline == headline &&
      listEquals(other.highlights, highlights) &&
      listEquals(other.files, files) &&
      listEquals(other.ledger, ledger) &&
      other.timestamp == timestamp &&
      other.testsPassed == testsPassed &&
      other.testsTotal == testsTotal &&
      other.branchesCleaned == branchesCleaned;

  @override
  int get hashCode => Object.hash(
    id,
    headline,
    Object.hashAll(highlights),
    Object.hashAll(files),
    Object.hashAll(ledger),
    timestamp,
    testsPassed,
    testsTotal,
    branchesCleaned,
  );
}

/// Unified sealed hierarchy for orchestrator cards rendered in the chat stream.
sealed class OrchestratorTimelineItem {
  const OrchestratorTimelineItem({required this.id, required this.timestamp});

  final String id;
  final DateTime timestamp;
}

/// Onboarding greeting with available agents and quick-intent chips.
class OrchestratorDesignGreetingItem extends OrchestratorTimelineItem {
  const OrchestratorDesignGreetingItem({
    required super.id,
    required super.timestamp,
    required this.message,
    required this.availableAgents,
    this.quickIntents = const [],
  });

  final String message;
  final List<OrchestratorAgentOption> availableAgents;
  final List<String> quickIntents;
}

/// A user utterance captured inside the conversational design stream.
class OrchestratorDesignUserItem extends OrchestratorTimelineItem {
  const OrchestratorDesignUserItem({
    required super.id,
    required super.timestamp,
    required this.text,
  });

  final String text;
}

/// Live interactive Blueprint Card for designing or editing an [OrchestratorMode].
class OrchestratorBlueprintItem extends OrchestratorTimelineItem {
  const OrchestratorBlueprintItem({
    required super.id,
    required super.timestamp,
    required this.draft,
    this.commentary,
  });

  final OrchestratorDraft draft;
  final String? commentary;
}

/// Opening split contract card.
class OrchestratorContractItem extends OrchestratorTimelineItem {
  const OrchestratorContractItem({
    required super.id,
    required super.timestamp,
    required this.contract,
  });

  final OrchestratorContract contract;
}

/// Peer-to-peer team dialogue bubble.
class OrchestratorPeerMessageItem extends OrchestratorTimelineItem {
  const OrchestratorPeerMessageItem({
    required super.id,
    required super.timestamp,
    required this.post,
  });

  final OrchestratorBoardPost post;
}

/// Subtle single-line auto-heal failover strip.
class OrchestratorAutoHealItem extends OrchestratorTimelineItem {
  const OrchestratorAutoHealItem({
    required super.id,
    required super.timestamp,
    required this.event,
  });

  final OrchestratorAutoHealEvent event;
}

/// Interactive human decision card.
class OrchestratorDecisionItem extends OrchestratorTimelineItem {
  const OrchestratorDecisionItem({
    required super.id,
    required super.timestamp,
    required this.request,
  });

  final OrchestratorDecisionRequest request;
}

/// Final merged delivery and per-role ledger card.
class OrchestratorDeliveryItem extends OrchestratorTimelineItem {
  const OrchestratorDeliveryItem({
    required super.id,
    required super.timestamp,
    required this.summary,
  });

  final OrchestratorDeliverySummary summary;
}
