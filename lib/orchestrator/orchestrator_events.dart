import 'package:flutter/foundation.dart';

import 'orchestrator_mode.dart';

/// Session tag placed on `<agent-message>` wakes sent from
/// [WorkspaceOrchestratorHost] to the coordinator so the coordinator kernel
/// processes the update while the main chat hides the duplicate raw wrapper
/// bubble (the structured war-room cards already render it cleanly).
const String orchestratorInternalSessionTag =
    '__baocode_orchestrator_internal__';

/// Marker embedded in the `<system-reminder>` of internal orchestrator worker,
/// handover, and isolated Design Studio sessions so storage catalogs
/// (`ClaudeSessions`) exclude them from the user's sidebar unconditionally.
const String orchestratorInternalSessionMarker =
    '<baocode-orchestrator-internal/>';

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
    this.effort = '',
    this.stage = OrchestratorRoleStage.build,
    this.permission = OrchestratorRolePermission.write,
  });

  final String memberId;
  final String roleName;
  final String scopeSummary;
  final List<String> filesOwned;
  final String agentLabel;
  final String model;
  final String effort;
  final OrchestratorRoleStage stage;
  final OrchestratorRolePermission permission;

  Map<String, Object?> toJson() => {
    'memberId': memberId,
    'roleName': roleName,
    'scopeSummary': scopeSummary,
    'filesOwned': filesOwned,
    'agentLabel': agentLabel,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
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
        effort: '${json['effort'] ?? ''}'.trim(),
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
      other.effort == effort &&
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
    effort,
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

  factory OrchestratorContract.fromJson(Map<Object?, Object?> json) {
    final rawEntries = json['entries'];
    return OrchestratorContract(
      id: (json['id'] as String?) ?? 'contract',
      modeName: (json['modeName'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      coordinatorLabel: (json['coordinatorLabel'] as String?) ?? '',
      entries: rawEntries is List
          ? [
              for (final item in rawEntries)
                if (item is Map) OrchestratorContractEntry.fromJson(item),
            ]
          : const [],
      createdAt:
          DateTime.tryParse('${json['createdAt'] ?? ''}') ?? DateTime.now(),
    );
  }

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
  humanIntervention('human_intervention'),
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
    this.fromEffort = '',
    required this.to,
    this.toAgent = '',
    this.toModel = '',
    this.toEffort = '',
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
  final String fromEffort;

  /// Target role/member name, `'指挥官'`, `'all'`, or `'你'`.
  final String to;
  final String toAgent;
  final String toModel;
  final String toEffort;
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
    if (fromEffort.isNotEmpty) 'fromEffort': fromEffort,
    'to': to,
    if (toAgent.isNotEmpty) 'toAgent': toAgent,
    if (toModel.isNotEmpty) 'toModel': toModel,
    if (toEffort.isNotEmpty) 'toEffort': toEffort,
    'kind': kind.id,
    'body': body,
    if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
    if (refs.isNotEmpty) 'refs': refs,
    'timestamp': timestamp.toIso8601String(),
    if (fromMemberId != null) 'fromMemberId': fromMemberId,
    if (fallbackNote != null) 'fallbackNote': fallbackNote,
  };

  factory OrchestratorBoardPost.fromJson(Map<Object?, Object?> json) {
    final rawFiles = json['files'];
    final rawRefs = json['refs'];
    return OrchestratorBoardPost(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      from: (json['from'] as String?) ?? '',
      fromAgent: (json['fromAgent'] as String?) ?? '',
      fromModel: (json['fromModel'] as String?) ?? '',
      fromEffort: (json['fromEffort'] as String?) ?? '',
      to: (json['to'] as String?) ?? '',
      toAgent: (json['toAgent'] as String?) ?? '',
      toModel: (json['toModel'] as String?) ?? '',
      toEffort: (json['toEffort'] as String?) ?? '',
      kind: OrchestratorBoardPostKind.parse(json['kind']),
      body: (json['body'] as String?) ?? '',
      files: rawFiles is List
          ? [for (final f in rawFiles) OrchestratorFileRef.fromJson(f)]
          : const [],
      refs: rawRefs is List
          ? [for (final r in rawRefs) if (r is num) r.toInt()]
          : const [],
      timestamp:
          DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now(),
      fromMemberId: json['fromMemberId'] as String?,
      fallbackNote: json['fallbackNote'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorBoardPost &&
      other.seq == seq &&
      other.from == from &&
      other.fromAgent == fromAgent &&
      other.fromModel == fromModel &&
      other.fromEffort == fromEffort &&
      other.to == to &&
      other.toAgent == toAgent &&
      other.toModel == toModel &&
      other.toEffort == toEffort &&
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
    fromEffort,
    to,
    toAgent,
    toModel,
    toEffort,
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

/// Review gate status tracked per v2 bound node (`orchestrator_mark`).
enum OrchestratorReviewStatus {
  pending('pending'),
  passed('passed'),
  rejected('rejected');

  const OrchestratorReviewStatus(this.id);

  final String id;

  static OrchestratorReviewStatus parse(Object? raw) {
    final value = raw is String ? raw.trim().toLowerCase() : '';
    return switch (value) {
      'passed' || 'pass' || 'approved' => passed,
      'rejected' || 'reject' => rejected,
      _ => pending,
    };
  }
}

/// Live v2 bound node state tracked for each worker spawned under a `.scheduler`
/// orchestration run.
@immutable
class OrchestratorNodeState {
  const OrchestratorNodeState({
    required this.name,
    required this.roleName,
    this.roleId = '',
    this.stage = OrchestratorRoleStage.build,
    required this.agentId,
    required this.agentLabel,
    required this.model,
    this.effort = '',
    this.sessionId,
    this.status = OrchestratorMemberStatus.working,
    this.worktreeBranch,
    this.worktreePath,
    this.filesOwned = const [],
    this.reviewStatus = OrchestratorReviewStatus.pending,
    this.reviewNote,
    this.rejectCount = 0,
    this.rejectOverrideApproved = false,
    this.fallbackCount = 0,
    this.failedOverFrom,
    this.hasWroteBoard = false,
    this.lastActivity = '',
    this.editedFilesCount = 0,
    this.hasUnmergedCommits = false,
    this.merged = false,
    this.startedAt,
    this.elapsed = Duration.zero,
    this.brief = '',
    this.traces = const [],
  });

  /// Unique human-readable short name allocated for this instance (e.g. `"后端"`,
  /// `"前端-2"`).
  final String name;

  /// Role name defined in the `.scheduler` file (e.g. `"前端"`).
  final String roleName;

  /// Optional role id defined in the `.scheduler` file.
  final String roleId;

  final OrchestratorRoleStage stage;
  final String agentId;
  final String agentLabel;
  final String model;
  final String effort;

  /// Bound native conversation / thread id (kept internal; never shown as raw
  /// UUID in coordinator progress reminders).
  final String? sessionId;

  final OrchestratorMemberStatus status;
  final String? worktreeBranch;
  final String? worktreePath;
  final List<String> filesOwned;
  final OrchestratorReviewStatus reviewStatus;
  final String? reviewNote;
  final int rejectCount;

  /// Set true when the user explicitly approves continuing after reaching
  /// `maxRejects`.
  final bool rejectOverrideApproved;

  final int fallbackCount;
  final String? failedOverFrom;
  final bool hasWroteBoard;
  final String lastActivity;
  final int editedFilesCount;
  final bool hasUnmergedCommits;
  final bool merged;
  final DateTime? startedAt;
  final Duration elapsed;
  final String brief;
  final List<OrchestratorTraceEntry> traces;

  /// Whether this node holds an active file write lock.
  bool get holdsWriteLock =>
      stage != OrchestratorRoleStage.verify &&
      filesOwned.isNotEmpty &&
      !status.isTerminal;

  /// Whether this node has an unmerged git worktree branch.
  bool get hasOpenWorktree =>
      status != OrchestratorMemberStatus.killed &&
      !merged &&
      ((worktreeBranch != null && worktreeBranch!.trim().isNotEmpty) ||
          hasUnmergedCommits);

  /// Projects into legacy [OrchestratorMemberState] so Wave 1 UI widgets keep
  /// rendering cleanly until Wave 2 migrates them directly to [OrchestratorNodeState].
  OrchestratorMemberState toMemberState() => OrchestratorMemberState(
    id: name,
    name: name,
    role: roleName,
    agentId: agentId,
    agentLabel: agentLabel,
    model: model,
    effort: effort,
    status: status,
    currentActivity: lastActivity,
    editedFilesCount: editedFilesCount,
    elapsed: elapsed,
    traces: traces,
    filesOwned: filesOwned,
    permission: stage == OrchestratorRoleStage.verify
        ? OrchestratorRolePermission.readOnly
        : OrchestratorRolePermission.write,
    stage: stage,
    worktreePath: worktreePath,
    worktreeBranch: worktreeBranch,
    hasUnmergedCommits: hasUnmergedCommits,
    failedOverFrom: failedOverFrom,
    rejectCount: rejectCount,
    threadId: sessionId,
    brief: brief,
    startedAt: startedAt,
  );

  OrchestratorNodeState copyWith({
    String? name,
    String? roleName,
    String? roleId,
    OrchestratorRoleStage? stage,
    String? agentId,
    String? agentLabel,
    String? model,
    String? effort,
    String? sessionId,
    OrchestratorMemberStatus? status,
    String? worktreeBranch,
    String? worktreePath,
    List<String>? filesOwned,
    OrchestratorReviewStatus? reviewStatus,
    String? reviewNote,
    bool clearReviewNote = false,
    int? rejectCount,
    bool? rejectOverrideApproved,
    int? fallbackCount,
    String? failedOverFrom,
    bool? hasWroteBoard,
    String? lastActivity,
    int? editedFilesCount,
    bool? hasUnmergedCommits,
    bool? merged,
    DateTime? startedAt,
    Duration? elapsed,
    String? brief,
    List<OrchestratorTraceEntry>? traces,
  }) => OrchestratorNodeState(
    name: name ?? this.name,
    roleName: roleName ?? this.roleName,
    roleId: roleId ?? this.roleId,
    stage: stage ?? this.stage,
    agentId: agentId ?? this.agentId,
    agentLabel: agentLabel ?? this.agentLabel,
    model: model ?? this.model,
    effort: effort ?? this.effort,
    sessionId: sessionId ?? this.sessionId,
    status: status ?? this.status,
    worktreeBranch: worktreeBranch ?? this.worktreeBranch,
    worktreePath: worktreePath ?? this.worktreePath,
    filesOwned: filesOwned ?? this.filesOwned,
    reviewStatus: reviewStatus ?? this.reviewStatus,
    reviewNote: clearReviewNote ? null : (reviewNote ?? this.reviewNote),
    rejectCount: rejectCount ?? this.rejectCount,
    rejectOverrideApproved:
        rejectOverrideApproved ?? this.rejectOverrideApproved,
    fallbackCount: fallbackCount ?? this.fallbackCount,
    failedOverFrom: failedOverFrom ?? this.failedOverFrom,
    hasWroteBoard: hasWroteBoard ?? this.hasWroteBoard,
    lastActivity: lastActivity ?? this.lastActivity,
    editedFilesCount: editedFilesCount ?? this.editedFilesCount,
    hasUnmergedCommits: hasUnmergedCommits ?? this.hasUnmergedCommits,
    merged: merged ?? this.merged,
    startedAt: startedAt ?? this.startedAt,
    elapsed: elapsed ?? this.elapsed,
    brief: brief ?? this.brief,
    traces: traces ?? this.traces,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'roleName': roleName,
    if (roleId.isNotEmpty) 'roleId': roleId,
    'stage': stage.id,
    'agentId': agentId,
    'agentLabel': agentLabel,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
    if (sessionId != null) 'sessionId': sessionId,
    'status': status.id,
    if (worktreeBranch != null) 'worktreeBranch': worktreeBranch,
    if (worktreePath != null) 'worktreePath': worktreePath,
    if (filesOwned.isNotEmpty) 'filesOwned': filesOwned,
    'reviewStatus': reviewStatus.id,
    if (reviewNote != null && reviewNote!.isNotEmpty) 'reviewNote': reviewNote,
    if (rejectCount > 0) 'rejectCount': rejectCount,
    if (rejectOverrideApproved) 'rejectOverrideApproved': true,
    if (fallbackCount > 0) 'fallbackCount': fallbackCount,
    if (failedOverFrom != null) 'failedOverFrom': failedOverFrom,
    if (hasWroteBoard) 'hasWroteBoard': true,
    if (lastActivity.isNotEmpty) 'lastActivity': lastActivity,
    if (editedFilesCount > 0) 'editedFilesCount': editedFilesCount,
    if (hasUnmergedCommits) 'hasUnmergedCommits': true,
    if (merged) 'merged': true,
    if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    if (elapsed > Duration.zero) 'elapsedSeconds': elapsed.inSeconds,
    if (brief.isNotEmpty) 'brief': brief,
    if (traces.isNotEmpty) 'traces': [for (final t in traces) t.toJson()],
  };

  factory OrchestratorNodeState.fromJson(Map<Object?, Object?> json) {
    final rawFiles = json['filesOwned'] ?? json['files_owned'];
    final rawTraces = json['traces'];
    final agentId = canonicalOrchestratorAgentId(
      '${json['agentId'] ?? json['agent'] ?? ''}',
    );
    final rawAgentLabel = '${json['agentLabel'] ?? json['agent'] ?? ''}'.trim();
    final name = '${json['name'] ?? json['id'] ?? ''}'.trim();
    final roleName = '${json['roleName'] ?? json['role'] ?? name}'.trim();
    return OrchestratorNodeState(
      name: name,
      roleName: roleName.isEmpty ? name : roleName,
      roleId: '${json['roleId'] ?? ''}'.trim(),
      stage: OrchestratorRoleStage.parse(json['stage']),
      agentId: agentId,
      agentLabel: rawAgentLabel.isEmpty
          ? defaultOrchestratorAgentLabel(agentId)
          : rawAgentLabel,
      model: '${json['model'] ?? ''}'.trim(),
      effort: '${json['effort'] ?? ''}'.trim(),
      sessionId: (json['sessionId'] ?? json['threadId']) as String?,
      status: OrchestratorMemberStatus.parse(json['status']),
      worktreeBranch: json['worktreeBranch'] as String?,
      worktreePath: json['worktreePath'] as String?,
      filesOwned: rawFiles is List
          ? [
              for (final f in rawFiles)
                if ('$f'.trim().isNotEmpty) '$f'.trim(),
            ]
          : const [],
      reviewStatus: OrchestratorReviewStatus.parse(json['reviewStatus']),
      reviewNote: json['reviewNote'] as String?,
      rejectCount: (json['rejectCount'] as num?)?.toInt() ?? 0,
      rejectOverrideApproved: json['rejectOverrideApproved'] == true,
      fallbackCount: (json['fallbackCount'] as num?)?.toInt() ?? 0,
      failedOverFrom: json['failedOverFrom'] as String?,
      hasWroteBoard: json['hasWroteBoard'] == true,
      lastActivity: '${json['lastActivity'] ?? json['currentActivity'] ?? ''}',
      editedFilesCount: (json['editedFilesCount'] as num?)?.toInt() ?? 0,
      hasUnmergedCommits: json['hasUnmergedCommits'] == true,
      merged: json['merged'] == true,
      startedAt: DateTime.tryParse('${json['startedAt'] ?? ''}'),
      elapsed: Duration(
        seconds: (json['elapsedSeconds'] as num?)?.toInt() ?? 0,
      ),
      brief: '${json['brief'] ?? ''}',
      traces: rawTraces is List
          ? [
              for (final t in rawTraces)
                if (t is Map) OrchestratorTraceEntry.fromJson(t),
            ]
          : const [],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorNodeState &&
      other.name == name &&
      other.roleName == roleName &&
      other.roleId == roleId &&
      other.stage == stage &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.effort == effort &&
      other.sessionId == sessionId &&
      other.status == status &&
      other.worktreeBranch == worktreeBranch &&
      other.worktreePath == worktreePath &&
      listEquals(other.filesOwned, filesOwned) &&
      other.reviewStatus == reviewStatus &&
      other.reviewNote == reviewNote &&
      other.rejectCount == rejectCount &&
      other.rejectOverrideApproved == rejectOverrideApproved &&
      other.fallbackCount == fallbackCount &&
      other.failedOverFrom == failedOverFrom &&
      other.hasWroteBoard == hasWroteBoard &&
      other.lastActivity == lastActivity &&
      other.editedFilesCount == editedFilesCount &&
      other.hasUnmergedCommits == hasUnmergedCommits &&
      other.merged == merged &&
      other.startedAt == startedAt &&
      other.elapsed == elapsed &&
      other.brief == brief &&
      listEquals(other.traces, traces);

  @override
  int get hashCode => Object.hashAll([
    name,
    roleName,
    roleId,
    stage,
    agentId,
    agentLabel,
    model,
    effort,
    sessionId,
    status,
    worktreeBranch,
    worktreePath,
    Object.hashAll(filesOwned),
    reviewStatus,
    reviewNote,
    rejectCount,
    rejectOverrideApproved,
    fallbackCount,
    failedOverFrom,
    hasWroteBoard,
    lastActivity,
    editedFilesCount,
    hasUnmergedCommits,
    merged,
    startedAt,
    elapsed,
    brief,
    Object.hashAll(traces),
  ]);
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

  factory OrchestratorTraceEntry.fromJson(Map<Object?, Object?> json) =>
      OrchestratorTraceEntry(
        kind: (json['kind'] as String?) ?? 'tool',
        detail: (json['detail'] as String?) ?? '',
        timestamp:
            DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now(),
      );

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
    this.effort = '',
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
  final String effort;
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
    String? effort,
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
    effort: effort ?? this.effort,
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
    if (effort.isNotEmpty) 'effort': effort,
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
    if (brief.isNotEmpty) 'brief': brief,
    if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    'traces': [for (final t in traces) t.toJson()],
  };

  factory OrchestratorMemberState.fromJson(Map<Object?, Object?> json) {
    final rawFiles = json['filesOwned'];
    final rawTraces = json['traces'];
    return OrchestratorMemberState(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      role: (json['role'] as String?) ?? '',
      agentId: (json['agentId'] as String?) ?? '',
      agentLabel: (json['agent'] as String?) ?? '',
      model: (json['model'] as String?) ?? '',
      effort: (json['effort'] as String?) ?? '',
      status: OrchestratorMemberStatus.parse(json['status']),
      currentActivity: (json['currentActivity'] as String?) ?? '',
      editedFilesCount: (json['editedFilesCount'] as num?)?.toInt() ?? 0,
      elapsed: Duration(
        seconds: (json['elapsedSeconds'] as num?)?.toInt() ?? 0,
      ),
      traces: rawTraces is List
          ? [
              for (final t in rawTraces)
                if (t is Map) OrchestratorTraceEntry.fromJson(t),
            ]
          : const [],
      filesOwned: rawFiles is List ? [for (final f in rawFiles) '$f'] : const [],
      permission: OrchestratorRolePermission.parse(json['permission']),
      stage: OrchestratorRoleStage.parse(json['stage']),
      worktreePath: json['worktreePath'] as String?,
      worktreeBranch: json['worktreeBranch'] as String?,
      hasUnmergedCommits: json['hasUnmergedCommits'] == true,
      fallback: OrchestratorFallback.parse(json['fallback']),
      failedOverFrom: json['failedOverFrom'] as String?,
      rejectCount: (json['rejectCount'] as num?)?.toInt() ?? 0,
      threadId: json['threadId'] as String?,
      brief: (json['brief'] as String?) ?? '',
      startedAt: DateTime.tryParse('${json['startedAt'] ?? ''}'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorMemberState &&
      other.id == id &&
      other.name == name &&
      other.role == role &&
      other.agentId == agentId &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.effort == effort &&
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
    effort,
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

  factory OrchestratorAutoHealEvent.fromJson(Map<Object?, Object?> json) {
    final rawRefs = json['contextRefs'];
    return OrchestratorAutoHealEvent(
      id: (json['id'] as String?) ?? '',
      memberId: (json['memberId'] as String?) ?? '',
      memberName: (json['memberName'] as String?) ?? '',
      fromAgent: (json['fromAgent'] as String?) ?? '',
      fromModel: (json['fromModel'] as String?) ?? '',
      toAgent: (json['toAgent'] as String?) ?? '',
      toModel: (json['toModel'] as String?) ?? '',
      reason: (json['reason'] as String?) ?? '',
      timestamp:
          DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now(),
      worktreeBranch: json['worktreeBranch'] as String?,
      contextRefs: rawRefs is List
          ? [for (final r in rawRefs) if (r is num) r.toInt()]
          : const [],
    );
  }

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

  factory OrchestratorDecisionRequest.fromJson(Map<Object?, Object?> json) {
    final rawOptions = json['options'];
    final rawWaiting = json['waitingMembers'];
    return OrchestratorDecisionRequest(
      id: (json['id'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      topic: (json['topic'] as String?) ?? '',
      question: (json['question'] as String?) ?? '',
      options: rawOptions is List
          ? [
              for (final o in rawOptions)
                if (o is Map) OrchestratorDecisionOption.fromJson(o),
            ]
          : const [],
      requestedBy: (json['requestedBy'] as String?) ?? '',
      timestamp:
          DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now(),
      waitingMembers: rawWaiting is List
          ? [for (final w in rawWaiting) '$w']
          : const [],
      resolvedOptionId: json['resolvedOptionId'] as String?,
      resolvedAnswer: json['resolvedAnswer'] as String?,
      resolvedAt: DateTime.tryParse('${json['resolvedAt'] ?? ''}'),
      customMentionTarget: json['customMentionTarget'] as String?,
    );
  }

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

  factory OrchestratorRoleLedgerEntry.fromJson(Map<Object?, Object?> json) =>
      OrchestratorRoleLedgerEntry(
        memberName: (json['memberName'] as String?) ?? '',
        modelSummary: (json['modelSummary'] as String?) ?? '',
        duration: Duration(
          seconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
        ),
      );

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

  factory OrchestratorDeliverySummary.fromJson(Map<Object?, Object?> json) {
    final rawHighlights = json['highlights'];
    final rawFiles = json['files'];
    final rawLedger = json['ledger'];
    return OrchestratorDeliverySummary(
      id: (json['id'] as String?) ?? '',
      headline: (json['headline'] as String?) ?? '',
      highlights: rawHighlights is List
          ? [for (final h in rawHighlights) '$h']
          : const [],
      files: rawFiles is List
          ? [for (final f in rawFiles) OrchestratorFileRef.fromJson(f)]
          : const [],
      ledger: rawLedger is List
          ? [
              for (final l in rawLedger)
                if (l is Map) OrchestratorRoleLedgerEntry.fromJson(l),
            ]
          : const [],
      timestamp:
          DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now(),
      testsPassed: (json['testsPassed'] as num?)?.toInt(),
      testsTotal: (json['testsTotal'] as num?)?.toInt(),
      branchesCleaned: json['branchesCleaned'] != false,
    );
  }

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

  Map<String, Object?> toJson() => switch (this) {
    OrchestratorDesignGreetingItem(
      :final message,
      :final availableAgents,
      :final quickIntents,
    ) =>
      {
        'type': 'greeting',
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'message': message,
        'availableAgents': [for (final a in availableAgents) a.toJson()],
        'quickIntents': quickIntents,
      },
    OrchestratorDesignUserItem(:final text) => {
      'type': 'design_user',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'text': text,
    },
    OrchestratorBlueprintItem(:final draft, :final commentary) => {
      'type': 'blueprint',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'draft': draft.toJson(),
      'commentary': ?commentary,
    },
    OrchestratorContractItem(:final contract) => {
      'type': 'contract',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'contract': contract.toJson(),
    },
    OrchestratorPeerMessageItem(:final post) => {
      'type': 'peer_message',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'post': post.toJson(),
    },
    OrchestratorAutoHealItem(:final event) => {
      'type': 'auto_heal',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'event': event.toJson(),
    },
    OrchestratorDecisionItem(:final request) => {
      'type': 'decision',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'request': request.toJson(),
    },
    OrchestratorDeliveryItem(:final summary) => {
      'type': 'delivery',
      'id': id,
      'timestamp': timestamp.toIso8601String(),
      'summary': summary.toJson(),
    },
  };

  static OrchestratorTimelineItem? fromJson(Map<Object?, Object?> json) {
    final type = json['type'] as String?;
    final id = (json['id'] as String?) ?? '';
    final timestamp =
        DateTime.tryParse('${json['timestamp'] ?? ''}') ?? DateTime.now();
    return switch (type) {
      'greeting' => OrchestratorDesignGreetingItem(
        id: id,
        timestamp: timestamp,
        message: (json['message'] as String?) ?? '',
        availableAgents: json['availableAgents'] is List
            ? [
                for (final a in json['availableAgents'] as List)
                  if (a is Map) OrchestratorAgentOption.fromJson(a),
              ]
            : const [],
        quickIntents: json['quickIntents'] is List
            ? [for (final q in json['quickIntents'] as List) '$q']
            : const [],
      ),
      'design_user' => OrchestratorDesignUserItem(
        id: id,
        timestamp: timestamp,
        text: (json['text'] as String?) ?? '',
      ),
      'blueprint' when json['draft'] is Map => OrchestratorBlueprintItem(
        id: id,
        timestamp: timestamp,
        draft: OrchestratorDraft.fromJson(json['draft'] as Map),
        commentary: json['commentary'] as String?,
      ),
      'contract' when json['contract'] is Map => OrchestratorContractItem(
        id: id,
        timestamp: timestamp,
        contract: OrchestratorContract.fromJson(json['contract'] as Map),
      ),
      'peer_message' when json['post'] is Map => OrchestratorPeerMessageItem(
        id: id,
        timestamp: timestamp,
        post: OrchestratorBoardPost.fromJson(json['post'] as Map),
      ),
      'auto_heal' when json['event'] is Map => OrchestratorAutoHealItem(
        id: id,
        timestamp: timestamp,
        event: OrchestratorAutoHealEvent.fromJson(json['event'] as Map),
      ),
      'decision' when json['request'] is Map => OrchestratorDecisionItem(
        id: id,
        timestamp: timestamp,
        request: OrchestratorDecisionRequest.fromJson(json['request'] as Map),
      ),
      'delivery' when json['summary'] is Map => OrchestratorDeliveryItem(
        id: id,
        timestamp: timestamp,
        summary: OrchestratorDeliverySummary.fromJson(json['summary'] as Map),
      ),
      _ => null,
    };
  }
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

/// Durable read-only snapshot of a completed orchestration run keyed by its
/// [OrchestratorDeliverySummary.id] so the user can reopen any historical
/// topology from the delivery record inside the chat stream.
@immutable
class OrchestratorRunArchive {
  const OrchestratorRunArchive({
    required this.id,
    required this.modeName,
    this.mode,
    required this.headline,
    this.contract,
    this.members = const [],
    this.board = const [],
    required this.completedAt,
  });

  final String id;
  final String modeName;
  final OrchestratorMode? mode;
  final String headline;
  final OrchestratorContract? contract;
  final List<OrchestratorMemberState> members;
  final List<OrchestratorBoardPost> board;
  final DateTime completedAt;

  OrchestratorMemberState? memberByIdOrName(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    for (final m in members) {
      if (m.id == trimmed || m.name == trimmed) return m;
    }
    final lower = trimmed.toLowerCase();
    for (final m in members) {
      if (m.id.toLowerCase() == lower ||
          m.name.toLowerCase() == lower ||
          m.role.toLowerCase() == lower) {
        return m;
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'modeName': modeName,
    if (mode != null) 'mode': mode!.toJson(),
    'headline': headline,
    if (contract != null) 'contract': contract!.toJson(),
    if (members.isNotEmpty)
      'members': [for (final m in members) m.toJson()],
    if (board.isNotEmpty) 'board': [for (final p in board) p.toJson()],
    'completedAt': completedAt.toIso8601String(),
  };

  factory OrchestratorRunArchive.fromJson(Map<Object?, Object?> json) {
    final rawMembers = json['members'];
    final rawBoard = json['board'];
    return OrchestratorRunArchive(
      id: (json['id'] as String?) ?? '',
      modeName: (json['modeName'] as String?) ?? '',
      mode: json['mode'] is Map
          ? OrchestratorMode.fromJson(json['mode'] as Map)
          : null,
      headline: (json['headline'] as String?) ?? '',
      contract: json['contract'] is Map
          ? OrchestratorContract.fromJson(json['contract'] as Map)
          : null,
      members: rawMembers is List
          ? [
              for (final item in rawMembers)
                if (item is Map) OrchestratorMemberState.fromJson(item),
            ]
          : const [],
      board: rawBoard is List
          ? [
              for (final item in rawBoard)
                if (item is Map) OrchestratorBoardPost.fromJson(item),
            ]
          : const [],
      completedAt:
          DateTime.tryParse('${json['completedAt'] ?? ''}') ?? DateTime.now(),
    );
  }
}

/// Ephemeral message shown strictly inside the isolated Design Studio overlay
/// (never persisted into the business conversation transcript).
@immutable
class OrchestratorDesignMessage {
  const OrchestratorDesignMessage({
    required this.isUser,
    required this.text,
    required this.timestamp,
  });

  final bool isUser;
  final String text;
  final DateTime timestamp;
}
