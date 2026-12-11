import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';

/// Sort order for [BaoSessionStore.listSessions].
enum BaoSessionSort {
  updatedDesc,
  updatedAsc,
  createdDesc,
  titleAsc,
  titleDesc,
}

/// Platform-owned metadata header for a BaoCode conversation.
///
/// Tracks the conversation's stable BaoCode [sessionId], owning [projectId],
/// currently active execution kernel ([activeKernelId]), and per-kernel
/// external session references ([kernelSessionRefs], e.g.
/// `{"claude-code": "cc_xxx", "antigravity-acp": "acp_yyy"}`) so the platform
/// can resume in-place on the same kernel or hand off losslessly across
/// kernels without depending on any external CLI's private storage directory.
class BaoSessionMeta {
  BaoSessionMeta({
    required this.sessionId,
    required this.projectId,
    required this.title,
    required this.activeKernelId,
    Map<String, String> kernelSessionRefs = const {},
    required this.createdAt,
    required this.updatedAt,
    this.entryCount = 0,
  }) : kernelSessionRefs = Map.unmodifiable(Map<String, String>.from(kernelSessionRefs));

  final String sessionId;
  final String projectId;
  final String title;
  final String activeKernelId;

  /// External session IDs reported by individual kernels for this conversation,
  /// keyed by kernel ID (e.g. `claude-code`, `antigravity-acp`, `codex`).
  final Map<String, String> kernelSessionRefs;

  final DateTime createdAt;
  final DateTime updatedAt;
  final int entryCount;

  /// Returns the external session ID previously recorded for [kernelId], or
  /// null when none exists.
  String? kernelSessionRef(String kernelId) => kernelSessionRefs[kernelId];

  BaoSessionMeta copyWith({
    String? sessionId,
    String? projectId,
    String? title,
    String? activeKernelId,
    Map<String, String>? kernelSessionRefs,
    DateTime? createdAt,
    DateTime? updatedAt,
    int? entryCount,
  }) => BaoSessionMeta(
    sessionId: sessionId ?? this.sessionId,
    projectId: projectId ?? this.projectId,
    title: title ?? this.title,
    activeKernelId: activeKernelId ?? this.activeKernelId,
    kernelSessionRefs: kernelSessionRefs ?? this.kernelSessionRefs,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    entryCount: entryCount ?? this.entryCount,
  );

  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'projectId': projectId,
    'title': title,
    'activeKernelId': activeKernelId,
    'kernelSessionRefs': kernelSessionRefs,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'entryCount': entryCount,
  };

  static BaoSessionMeta? fromJson(Object? json) {
    if (json is! Map) return null;
    final sessionId = json['sessionId'];
    final projectId = json['projectId'];
    final activeKernelId = json['activeKernelId'];
    if (sessionId is! String || sessionId.trim().isEmpty) return null;
    if (projectId is! String || projectId.trim().isEmpty) return null;
    if (activeKernelId is! String || activeKernelId.trim().isEmpty) return null;

    final refs = <String, String>{};
    final rawRefs = json['kernelSessionRefs'];
    if (rawRefs is Map) {
      for (final entry in rawRefs.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String &&
            key.trim().isNotEmpty &&
            value is String &&
            value.trim().isNotEmpty) {
          refs[key.trim()] = value.trim();
        }
      }
    }

    final createdAt = _parseDateTime(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final updatedAt = _parseDateTime(json['updatedAt']) ?? createdAt;
    final rawCount = json['entryCount'];
    final entryCount = rawCount is int && rawCount >= 0 ? rawCount : 0;

    return BaoSessionMeta(
      sessionId: sessionId.trim(),
      projectId: projectId.trim(),
      title: json['title'] is String ? json['title'] as String : '',
      activeKernelId: activeKernelId.trim(),
      kernelSessionRefs: refs,
      createdAt: createdAt,
      updatedAt: updatedAt,
      entryCount: entryCount,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BaoSessionMeta &&
      other.sessionId == sessionId &&
      other.projectId == projectId &&
      other.title == title &&
      other.activeKernelId == activeKernelId &&
      _mapEquals(other.kernelSessionRefs, kernelSessionRefs) &&
      other.createdAt.toUtc() == createdAt.toUtc() &&
      other.updatedAt.toUtc() == updatedAt.toUtc() &&
      other.entryCount == entryCount;

  @override
  int get hashCode => Object.hash(
    sessionId,
    projectId,
    title,
    activeKernelId,
    Object.hashAllUnordered([
      for (final e in kernelSessionRefs.entries) Object.hash(e.key, e.value),
    ]),
    createdAt.toUtc(),
    updatedAt.toUtc(),
    entryCount,
  );

  @override
  String toString() =>
      'BaoSessionMeta(sessionId: $sessionId, projectId: $projectId, '
      'activeKernelId: $activeKernelId, title: "$title")';
}

/// Kernel-agnostic standard IR entry in a BaoCode conversation ledger.
sealed class BaoSessionEntry {
  const BaoSessionEntry({
    this.id,
    this.timestamp,
    this.kernelId,
  });

  /// Stable entry identifier (auto-generated when omitted on append).
  final String? id;

  /// UTC timestamp of when this entry occurred.
  final DateTime? timestamp;

  /// Execution kernel associated with this entry (e.g. `claude-code`,
  /// `antigravity-acp`, `codex`).
  final String? kernelId;

  /// Discriminator written into JSONL (`user_message`, `assistant_text`,
  /// `thinking_summary`, `tool_call`, `file_change`, `kernel_switch`).
  String get type;

  BaoSessionEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  });

  Map<String, Object?> toJson();

  static BaoSessionEntry? fromJson(Object? json) {
    if (json is! Map) return null;
    final type = json['type'];
    if (type is! String) return null;

    final id = _stringOrNull(json['id']);
    final timestamp = _parseDateTime(json['timestamp']);
    final kernelId = _stringOrNull(json['kernelId']);

    switch (type) {
      case UserMessageEntry.typeName:
        final text = json['text'];
        if (text is! String) return null;
        final rawAttachments = json['attachments'];
        final attachments = rawAttachments is List
            ? [
                for (final a in rawAttachments)
                  if (a is String && a.isNotEmpty) a,
              ]
            : const <String>[];
        return UserMessageEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId,
          text: text,
          attachments: attachments,
          fromAgent: _stringOrNull(json['fromAgent']),
          fromSession: _stringOrNull(json['fromSession']),
        );

      case AssistantTextEntry.typeName:
        final text = json['text'];
        if (text is! String) return null;
        return AssistantTextEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId,
          text: text,
          model: _stringOrNull(json['model']),
          finalReply: json['finalReply'] == true,
        );

      case ThinkingSummaryEntry.typeName:
        final summary = json['summary'];
        if (summary is! String) return null;
        return ThinkingSummaryEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId,
          summary: summary,
          tokens: json['tokens'] is int ? json['tokens'] as int : null,
          seconds: json['seconds'] is int ? json['seconds'] as int : null,
        );

      case ToolCallEntry.typeName:
        final toolName = json['toolName'];
        if (toolName is! String || toolName.trim().isEmpty) return null;
        final rawInput = json['input'];
        final input = rawInput is Map
            ? <String, Object?>{
                for (final e in rawInput.entries) '${e.key}': e.value,
              }
            : const <String, Object?>{};
        final status = json['status'] is String && (json['status'] as String).isNotEmpty
            ? json['status'] as String
            : 'succeeded';
        return ToolCallEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId,
          toolName: toolName,
          callId: _stringOrNull(json['callId']),
          kind: _stringOrNull(json['kind']),
          input: input,
          output: json['output'] is String ? json['output'] as String : null,
          isError: json['isError'] == true,
          status: status,
        );

      case FileChangeEntry.typeName:
        final path = json['path'];
        if (path is! String || path.trim().isEmpty) return null;
        final op = json['operation'] is String && (json['operation'] as String).isNotEmpty
            ? json['operation'] as String
            : 'modified';
        return FileChangeEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId,
          path: path,
          operation: op,
          added: json['added'] is int ? json['added'] as int : 0,
          removed: json['removed'] is int ? json['removed'] as int : 0,
          diff: json['diff'] is String ? json['diff'] as String : null,
          summary: _stringOrNull(json['summary']),
        );

      case KernelSwitchEntry.typeName:
        final fromKernel = json['fromKernel'];
        final toKernel = json['toKernel'];
        if (fromKernel is! String || fromKernel.trim().isEmpty) return null;
        if (toKernel is! String || toKernel.trim().isEmpty) return null;
        return KernelSwitchEntry(
          id: id,
          timestamp: timestamp,
          kernelId: kernelId ?? toKernel.trim(),
          fromKernel: fromKernel.trim(),
          toKernel: toKernel.trim(),
          fromName: _stringOrNull(json['fromName']),
          toName: _stringOrNull(json['toName']),
          account: _stringOrNull(json['account']),
        );

      default:
        return null;
    }
  }
}

/// User prompt entry.
final class UserMessageEntry extends BaoSessionEntry {
  const UserMessageEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.text,
    this.attachments = const [],
    this.fromAgent,
    this.fromSession,
  });

  static const String typeName = 'user_message';

  final String text;
  final List<String> attachments;
  final String? fromAgent;
  final String? fromSession;

  @override
  String get type => typeName;

  @override
  UserMessageEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => UserMessageEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? kernelId,
    text: text,
    attachments: List.unmodifiable(attachments),
    fromAgent: fromAgent,
    fromSession: fromSession,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'text': text,
    if (attachments.isNotEmpty) 'attachments': attachments,
    if (fromAgent != null) 'fromAgent': fromAgent,
    if (fromSession != null) 'fromSession': fromSession,
  };

  @override
  bool operator ==(Object other) =>
      other is UserMessageEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.text == text &&
      _listEquals(other.attachments, attachments) &&
      other.fromAgent == fromAgent &&
      other.fromSession == fromSession;

  @override
  int get hashCode => Object.hash(
    type,
    id,
    timestamp?.toUtc(),
    kernelId,
    text,
    Object.hashAll(attachments),
    fromAgent,
    fromSession,
  );
}

/// Assistant reply text entry.
final class AssistantTextEntry extends BaoSessionEntry {
  const AssistantTextEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.text,
    this.model,
    this.finalReply = false,
  });

  static const String typeName = 'assistant_text';

  final String text;
  final String? model;
  final bool finalReply;

  @override
  String get type => typeName;

  @override
  AssistantTextEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => AssistantTextEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? kernelId,
    text: text,
    model: model,
    finalReply: finalReply,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'text': text,
    if (model != null) 'model': model,
    if (finalReply) 'finalReply': true,
  };

  @override
  bool operator ==(Object other) =>
      other is AssistantTextEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.text == text &&
      other.model == model &&
      other.finalReply == finalReply;

  @override
  int get hashCode => Object.hash(
    type,
    id,
    timestamp?.toUtc(),
    kernelId,
    text,
    model,
    finalReply,
  );
}

/// Condensed reasoning / thinking trace summary entry.
final class ThinkingSummaryEntry extends BaoSessionEntry {
  const ThinkingSummaryEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.summary,
    this.tokens,
    this.seconds,
  });

  static const String typeName = 'thinking_summary';

  final String summary;
  final int? tokens;
  final int? seconds;

  @override
  String get type => typeName;

  @override
  ThinkingSummaryEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => ThinkingSummaryEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? kernelId,
    summary: summary,
    tokens: tokens,
    seconds: seconds,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'summary': summary,
    if (tokens != null) 'tokens': tokens,
    if (seconds != null) 'seconds': seconds,
  };

  @override
  bool operator ==(Object other) =>
      other is ThinkingSummaryEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.summary == summary &&
      other.tokens == tokens &&
      other.seconds == seconds;

  @override
  int get hashCode =>
      Object.hash(type, id, timestamp?.toUtc(), kernelId, summary, tokens, seconds);
}

/// Tool invocation and its result.
final class ToolCallEntry extends BaoSessionEntry {
  const ToolCallEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.toolName,
    this.callId,
    this.kind,
    this.input = const {},
    this.output,
    this.isError = false,
    this.status = 'succeeded',
  });

  static const String typeName = 'tool_call';

  final String toolName;
  final String? callId;
  final String? kind;
  final Map<String, Object?> input;
  final String? output;
  final bool isError;
  final String status;

  @override
  String get type => typeName;

  @override
  ToolCallEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => ToolCallEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? kernelId,
    toolName: toolName,
    callId: callId,
    kind: kind,
    input: Map.unmodifiable(Map<String, Object?>.from(input)),
    output: output,
    isError: isError,
    status: status,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'toolName': toolName,
    if (callId != null) 'callId': callId,
    if (kind != null) 'kind': kind,
    if (input.isNotEmpty) 'input': input,
    if (output != null) 'output': output,
    if (isError) 'isError': true,
    'status': status,
  };

  @override
  bool operator ==(Object other) =>
      other is ToolCallEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.toolName == toolName &&
      other.callId == callId &&
      other.kind == kind &&
      _deepEquals(other.input, input) &&
      other.output == output &&
      other.isError == isError &&
      other.status == status;

  @override
  int get hashCode => Object.hash(
    type,
    id,
    timestamp?.toUtc(),
    kernelId,
    toolName,
    callId,
    kind,
    _encodeSafeJson(input),
    output,
    isError,
    status,
  );
}

/// File modification / creation / deletion record.
final class FileChangeEntry extends BaoSessionEntry {
  const FileChangeEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.path,
    this.operation = 'modified',
    this.added = 0,
    this.removed = 0,
    this.diff,
    this.summary,
  });

  static const String typeName = 'file_change';

  final String path;
  final String operation;
  final int added;
  final int removed;
  final String? diff;
  final String? summary;

  @override
  String get type => typeName;

  @override
  FileChangeEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => FileChangeEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? kernelId,
    path: path,
    operation: operation,
    added: added,
    removed: removed,
    diff: diff,
    summary: summary,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'path': path,
    'operation': operation,
    'added': added,
    'removed': removed,
    if (diff != null) 'diff': diff,
    if (summary != null) 'summary': summary,
  };

  @override
  bool operator ==(Object other) =>
      other is FileChangeEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.path == path &&
      other.operation == operation &&
      other.added == added &&
      other.removed == removed &&
      other.diff == diff &&
      other.summary == summary;

  @override
  int get hashCode => Object.hash(
    type,
    id,
    timestamp?.toUtc(),
    kernelId,
    path,
    operation,
    added,
    removed,
    diff,
    summary,
  );
}

/// Cross-kernel handoff (or same-kernel account switch) marker in the ledger.
final class KernelSwitchEntry extends BaoSessionEntry {
  const KernelSwitchEntry({
    super.id,
    super.timestamp,
    super.kernelId,
    required this.fromKernel,
    required this.toKernel,
    this.fromName,
    this.toName,
    this.account,
  });

  static const String typeName = 'kernel_switch';

  final String fromKernel;
  final String toKernel;
  final String? fromName;
  final String? toName;
  final String? account;

  bool get isAccountSwitch => fromKernel == toKernel;

  @override
  String get type => typeName;

  @override
  KernelSwitchEntry _withDefaults({
    required String id,
    required DateTime timestamp,
    required String kernelId,
  }) => KernelSwitchEntry(
    id: this.id ?? id,
    timestamp: (this.timestamp ?? timestamp).toUtc(),
    kernelId: this.kernelId ?? toKernel,
    fromKernel: fromKernel,
    toKernel: toKernel,
    fromName: fromName,
    toName: toName,
    account: account,
  );

  @override
  Map<String, Object?> toJson() => {
    'type': type,
    if (id != null) 'id': id,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
    if (kernelId != null) 'kernelId': kernelId,
    'fromKernel': fromKernel,
    'toKernel': toKernel,
    if (fromName != null) 'fromName': fromName,
    if (toName != null) 'toName': toName,
    if (account != null) 'account': account,
  };

  @override
  bool operator ==(Object other) =>
      other is KernelSwitchEntry &&
      other.id == id &&
      other.timestamp?.toUtc() == timestamp?.toUtc() &&
      other.kernelId == kernelId &&
      other.fromKernel == fromKernel &&
      other.toKernel == toKernel &&
      other.fromName == fromName &&
      other.toName == toName &&
      other.account == account;

  @override
  int get hashCode => Object.hash(
    type,
    id,
    timestamp?.toUtc(),
    kernelId,
    fromKernel,
    toKernel,
    fromName,
    toName,
    account,
  );
}

/// Complete loaded conversation asset (metadata header + ordered entry stream).
class BaoSessionData {
  BaoSessionData({
    required this.meta,
    required List<BaoSessionEntry> entries,
  }) : entries = List.unmodifiable(entries);

  final BaoSessionMeta meta;
  final List<BaoSessionEntry> entries;

  String get sessionId => meta.sessionId;
  String get projectId => meta.projectId;
  String get title => meta.title;
  String get activeKernelId => meta.activeKernelId;
  Map<String, String> get kernelSessionRefs => meta.kernelSessionRefs;
}

/// Platform-owned standard conversation asset store at `<data>/sessions/`.
///
/// Layout:
/// - `<sessionsDir>/index.json` — lightweight metadata index for fast listing
///   and lookup (automatically rebuilt from `.jsonl` files if missing or
///   corrupted).
/// - `<sessionsDir>/<projectId>/<sessionId>.jsonl` — append-only JSONL ledger
///   storing initial `meta`, standard IR `entry` lines, and `meta_patch`
///   updates (renames, external `kernelSessionRefs`, active kernel switches).
class BaoSessionStore {
  BaoSessionStore({
    String? sessionsDir,
    DataDirectory? dataDirectory,
    DateTime Function()? now,
  }) : sessionsDir =
           sessionsDir ?? (dataDirectory ?? DataDirectory.current).sessionsDir,
       _now = now ?? DateTime.now;

  static const int schemaVersion = 1;

  /// Default character budget for [exportHandoffMarkdown].
  static const int defaultHandoffMaxChars = 120000;

  /// Root directory for all platform-owned sessions (`<data>/sessions`).
  final String sessionsDir;

  final DateTime Function() _now;
  Future<void> _queue = Future<void>.value();

  /// Path to the lightweight session metadata index.
  String get indexFilePath => p.join(sessionsDir, 'index.json');

  /// Canonical JSONL file path for [sessionId] under [projectId].
  String sessionFilePath(String projectId, String sessionId) {
    final safeProject = _validateSafeSegment(projectId, 'projectId');
    final safeSession = _validateSafeSegment(sessionId, 'sessionId');
    return p.join(sessionsDir, safeProject, '$safeSession.jsonl');
  }

  /// Creates a new platform-owned conversation under [projectId] with initial
  /// execution kernel [kernelId].
  Future<BaoSessionMeta> createSession({
    required String projectId,
    required String kernelId,
    String? title,
    String? sessionId,
    Map<String, String> kernelSessionRefs = const {},
  }) => _synchronized(() async {
    final safeProject = _validateSafeSegment(projectId, 'projectId');
    final trimmedKernel = kernelId.trim();
    if (trimmedKernel.isEmpty) {
      throw ArgumentError.value(kernelId, 'kernelId', 'must not be empty');
    }
    final now = _now().toUtc();
    final resolvedSessionId = sessionId != null
        ? _validateSafeSegment(sessionId, 'sessionId')
        : _generateSessionId(now);
    final sanitizedRefs = <String, String>{
      for (final entry in kernelSessionRefs.entries)
        if (entry.key.trim().isNotEmpty && entry.value.trim().isNotEmpty)
          entry.key.trim(): entry.value.trim(),
    };
    final meta = BaoSessionMeta(
      sessionId: resolvedSessionId,
      projectId: safeProject,
      title: (title ?? '').trim(),
      activeKernelId: trimmedKernel,
      kernelSessionRefs: sanitizedRefs,
      createdAt: now,
      updatedAt: now,
      entryCount: 0,
    );

    final file = File(sessionFilePath(safeProject, resolvedSessionId));
    await file.parent.create(recursive: true);
    final headerRecord = <String, Object?>{
      'recordType': 'meta',
      'schemaVersion': schemaVersion,
      ...meta.toJson(),
    };
    await writeFileAtomically(file, '${jsonEncode(headerRecord)}\n');

    final index = await _loadIndex();
    index[resolvedSessionId] = meta;
    await _saveIndex(index);
    return meta;
  });

  /// Appends a single [entry] to [sessionId] atomically and updates the index.
  Future<BaoSessionEntry> appendEntry(
    String sessionId,
    BaoSessionEntry entry,
  ) async {
    final written = await appendEntries(sessionId, [entry]);
    return written.single;
  }

  /// Appends [entries] to [sessionId] in a single atomic flushed write and
  /// updates the index.
  Future<List<BaoSessionEntry>> appendEntries(
    String sessionId,
    List<BaoSessionEntry> entries,
  ) => _synchronized(() async {
    final safeSession = _validateSafeSegment(sessionId, 'sessionId');
    if (entries.isEmpty) return const [];

    final index = await _loadIndex();
    final meta = await _resolveMetaLocked(safeSession, index);
    if (meta == null) {
      throw StateError('BaoSessionStore: session "$safeSession" does not exist');
    }

    final file = File(sessionFilePath(meta.projectId, safeSession));
    if (!await file.exists()) {
      throw StateError(
        'BaoSessionStore: ledger file missing for session "$safeSession"',
      );
    }

    var activeKernel = meta.activeKernelId;
    var latestAt = meta.updatedAt;
    final stored = <BaoSessionEntry>[];
    final buffer = StringBuffer();

    for (final raw in entries) {
      final ts = (raw.timestamp ?? _now()).toUtc();
      if (ts.isAfter(latestAt)) latestAt = ts;
      final normalized = raw._withDefaults(
        id: _generateEntryId(ts),
        timestamp: ts,
        kernelId: activeKernel,
      );
      if (normalized case KernelSwitchEntry(:final toKernel)) {
        activeKernel = toKernel;
      }
      stored.add(normalized);
      buffer.writeln(
        jsonEncode({'recordType': 'entry', 'entry': normalized.toJson()}),
      );
    }

    await file.writeAsBytes(
      utf8.encode(buffer.toString()),
      mode: FileMode.append,
      flush: true,
    );

    index[safeSession] = meta.copyWith(
      activeKernelId: activeKernel,
      updatedAt: latestAt,
      entryCount: meta.entryCount + stored.length,
    );
    await _saveIndex(index);
    return List.unmodifiable(stored);
  });

  /// Records a cross-kernel handoff (or same-kernel account switch) entry in
  /// [sessionId] and updates [BaoSessionMeta.activeKernelId] to [toKernel].
  Future<KernelSwitchEntry> recordKernelSwitch(
    String sessionId, {
    required String fromKernel,
    required String toKernel,
    String? fromName,
    String? toName,
    String? account,
  }) => _synchronized(() async {
    final safeSession = _validateSafeSegment(sessionId, 'sessionId');
    final trimmedFrom = fromKernel.trim();
    final trimmedTo = toKernel.trim();
    if (trimmedFrom.isEmpty) {
      throw ArgumentError.value(fromKernel, 'fromKernel', 'must not be empty');
    }
    if (trimmedTo.isEmpty) {
      throw ArgumentError.value(toKernel, 'toKernel', 'must not be empty');
    }

    final index = await _loadIndex();
    final meta = await _resolveMetaLocked(safeSession, index);
    if (meta == null) {
      throw StateError('BaoSessionStore: session "$safeSession" does not exist');
    }

    final file = File(sessionFilePath(meta.projectId, safeSession));
    if (!await file.exists()) {
      throw StateError(
        'BaoSessionStore: ledger file missing for session "$safeSession"',
      );
    }

    final ts = _now().toUtc();
    final entry = KernelSwitchEntry(
      id: _generateEntryId(ts),
      timestamp: ts,
      kernelId: trimmedTo,
      fromKernel: trimmedFrom,
      toKernel: trimmedTo,
      fromName: _nonEmptyOrNull(fromName),
      toName: _nonEmptyOrNull(toName),
      account: _nonEmptyOrNull(account),
    );

    final buffer = StringBuffer()
      ..writeln(jsonEncode({'recordType': 'entry', 'entry': entry.toJson()}))
      ..writeln(
        jsonEncode({
          'recordType': 'meta_patch',
          'activeKernelId': trimmedTo,
          'updatedAt': ts.toIso8601String(),
        }),
      );

    await file.writeAsBytes(
      utf8.encode(buffer.toString()),
      mode: FileMode.append,
      flush: true,
    );

    final updatedAt = ts.isAfter(meta.updatedAt) ? ts : meta.updatedAt;
    index[safeSession] = meta.copyWith(
      activeKernelId: trimmedTo,
      updatedAt: updatedAt,
      entryCount: meta.entryCount + 1,
    );
    await _saveIndex(index);
    return entry;
  });

  /// Records or updates the external session ID mapping for [kernelId] on
  /// [sessionId] (e.g. `{"claude-code": "cc_xxx", "antigravity-acp": "acp_yyy"}`).
  ///
  /// Passing an empty [externalSessionId] removes the mapping for [kernelId].
  Future<BaoSessionMeta> setKernelSessionRef(
    String sessionId,
    String kernelId,
    String externalSessionId,
  ) => _synchronized(() async {
    final safeSession = _validateSafeSegment(sessionId, 'sessionId');
    final trimmedKernel = kernelId.trim();
    if (trimmedKernel.isEmpty) {
      throw ArgumentError.value(kernelId, 'kernelId', 'must not be empty');
    }

    final index = await _loadIndex();
    final meta = await _resolveMetaLocked(safeSession, index);
    if (meta == null) {
      throw StateError('BaoSessionStore: session "$safeSession" does not exist');
    }

    final file = File(sessionFilePath(meta.projectId, safeSession));
    if (!await file.exists()) {
      throw StateError(
        'BaoSessionStore: ledger file missing for session "$safeSession"',
      );
    }

    final nextRefs = Map<String, String>.from(meta.kernelSessionRefs);
    final trimmedExternal = externalSessionId.trim();
    if (trimmedExternal.isEmpty) {
      nextRefs.remove(trimmedKernel);
    } else {
      nextRefs[trimmedKernel] = trimmedExternal;
    }

    final ts = _now().toUtc();
    final patch = {
      'recordType': 'meta_patch',
      'kernelSessionRefs': nextRefs,
      'updatedAt': ts.toIso8601String(),
    };
    await file.writeAsBytes(
      utf8.encode('${jsonEncode(patch)}\n'),
      mode: FileMode.append,
      flush: true,
    );

    final updatedAt = ts.isAfter(meta.updatedAt) ? ts : meta.updatedAt;
    final updated = meta.copyWith(
      kernelSessionRefs: nextRefs,
      updatedAt: updatedAt,
    );
    index[safeSession] = updated;
    await _saveIndex(index);
    return updated;
  });

  /// Loads the full metadata header and ordered IR entries for [sessionId], or
  /// null if [sessionId] does not exist.
  Future<BaoSessionData?> loadSession(String sessionId) =>
      _synchronized(() async {
        final safeSession = _tryValidateSafeSegment(sessionId);
        if (safeSession == null) return null;

        final index = await _loadIndex();
        final meta = await _resolveMetaLocked(safeSession, index);
        if (meta == null) return null;

        final file = File(sessionFilePath(meta.projectId, safeSession));
        if (!await file.exists()) return null;
        return _readSessionFile(file);
      });

  /// Lists sessions (optionally filtered to [projectId]), sorted by [sort]
  /// (defaulting to newest [BaoSessionMeta.updatedAt] first).
  Future<List<BaoSessionMeta>> listSessions({
    String? projectId,
    BaoSessionSort sort = BaoSessionSort.updatedDesc,
  }) => _synchronized(() async {
    final filterProject = projectId == null ? null : _tryValidateSafeSegment(projectId);
    if (projectId != null && filterProject == null) return const [];

    final index = await _loadIndex();
    final results = <BaoSessionMeta>[
      for (final meta in index.values)
        if (filterProject == null || meta.projectId == filterProject) meta,
    ];
    results.sort((a, b) => _compareMeta(a, b, sort));
    return List.unmodifiable(results);
  });

  /// Deletes [sessionId] from disk and removes it from `index.json`. Returns
  /// true if the session existed and was deleted.
  Future<bool> deleteSession(String sessionId) => _synchronized(() async {
    final safeSession = _tryValidateSafeSegment(sessionId);
    if (safeSession == null) return false;

    final index = await _loadIndex();
    final meta = await _resolveMetaLocked(safeSession, index);
    if (meta == null) return false;

    var removed = index.remove(safeSession) != null;
    final file = File(sessionFilePath(meta.projectId, safeSession));
    if (await file.exists()) {
      await file.delete();
      removed = true;
      await _pruneEmptyParent(file.parent);
    }

    if (removed) {
      await _saveIndex(index);
    }
    return removed;
  });

  /// Updates [BaoSessionMeta.title] for [sessionId]. Returns null if not found.
  Future<BaoSessionMeta?> renameSession(String sessionId, String title) =>
      _synchronized(() async {
        final safeSession = _tryValidateSafeSegment(sessionId);
        if (safeSession == null) return null;

        final index = await _loadIndex();
        final meta = await _resolveMetaLocked(safeSession, index);
        if (meta == null) return null;

        final file = File(sessionFilePath(meta.projectId, safeSession));
        if (!await file.exists()) return null;

        final trimmedTitle = title.trim();
        final ts = _now().toUtc();
        final patch = {
          'recordType': 'meta_patch',
          'title': trimmedTitle,
          'updatedAt': ts.toIso8601String(),
        };
        await file.writeAsBytes(
          utf8.encode('${jsonEncode(patch)}\n'),
          mode: FileMode.append,
          flush: true,
        );

        final updatedAt = ts.isAfter(meta.updatedAt) ? ts : meta.updatedAt;
        final updated = meta.copyWith(title: trimmedTitle, updatedAt: updatedAt);
        index[safeSession] = updated;
        await _saveIndex(index);
        return updated;
      });

  /// Rebuilds `index.json` by scanning every `<projectId>/<sessionId>.jsonl`
  /// file under [sessionsDir]. Returns the number of indexed sessions.
  Future<int> rebuildIndex() => _synchronized(() async {
    final scanned = await _scanAllSessions();
    if (scanned.isNotEmpty || await File(indexFilePath).exists()) {
      await _saveIndex(scanned);
    }
    return scanned.length;
  });

  /// Exports a standard cross-kernel handoff Markdown transcript directly from
  /// BaoCode's own ledger for [sessionId], with zero dependency on external
  /// CLI directories such as `~/.claude`.
  ///
  /// Returns null when [sessionId] does not exist or contains no substantive
  /// handoff content.
  Future<String?> exportHandoffMarkdown(
    String sessionId, {
    int maxChars = defaultHandoffMaxChars,
    bool includeThinking = false,
  }) async {
    if (maxChars <= 0) {
      throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
    }
    final data = await loadSession(sessionId);
    if (data == null) return null;
    return renderHandoffMarkdown(
      data,
      maxChars: maxChars,
      includeThinking: includeThinking,
    );
  }

  /// Renders a loaded [BaoSessionData] into standard cross-kernel handoff
  /// Markdown (including turns, tool call summaries, file changes, and kernel
  /// switch trail), strictly enforcing [maxChars].
  static String? renderHandoffMarkdown(
    BaoSessionData session, {
    int maxChars = defaultHandoffMaxChars,
    bool includeThinking = false,
  }) {
    if (maxChars <= 0) {
      throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
    }
    final sections = <_RenderedSection>[];
    var turn = 0;

    for (final entry in session.entries) {
      switch (entry) {
        case UserMessageEntry(:final text, :final attachments, :final fromAgent):
          final cleaned = _stripSystemReminders(text);
          final parts = <String>[
            if (cleaned.isNotEmpty) cleaned,
            for (final attachment in attachments) '[attachment: $attachment]',
          ];
          if (parts.isEmpty) continue;
          turn++;
          final senderSuffix = fromAgent != null ? ' ($fromAgent)' : '';
          final body = '## [$turn] User$senderSuffix\n\n${parts.join('\n\n')}';
          sections.add(_RenderedSection(full: body));

        case AssistantTextEntry(:final text, :final kernelId, :final model):
          final cleaned = _stripSystemReminders(text);
          if (cleaned.isEmpty) continue;
          turn++;
          final tagParts = <String>[
            if (kernelId != null && kernelId.isNotEmpty) kernelId,
            if (model != null && model.isNotEmpty) model,
          ];
          final tag = tagParts.isEmpty ? '' : ' [${tagParts.join(' / ')}]';
          final body = '## [$turn] Assistant$tag\n\n$cleaned';
          sections.add(_RenderedSection(full: body));

        case ThinkingSummaryEntry(:final summary):
          if (!includeThinking) continue;
          final cleaned = summary.trim();
          if (cleaned.isEmpty) continue;
          sections.add(
            _RenderedSection(full: '> Thinking summary: $cleaned'),
          );

        case ToolCallEntry(
          :final toolName,
          :final callId,
          :final input,
          :final output,
          :final isError,
          :final status,
        ):
          final idLabel = callId != null && callId.isNotEmpty ? ' ($callId)' : '';
          final payload = _encodeSafeJson(_stripBinaryBlobs(input));
          final fullBuf = StringBuffer(
            '### Tool Call: $toolName$idLabel\n```json\n$payload\n```',
          );
          final failed = isError || status == 'failed' || status == 'denied';
          if (output != null && output.isNotEmpty) {
            final errTag = failed ? ' [ERROR]' : '';
            fullBuf
              ..write('\n\n### Tool Result: $toolName$idLabel$errTag\n')
              ..write(output);
          }
          final statusTag = failed ? 'ERROR' : status;
          final compact = '### Tool Summary: $toolName$idLabel [$statusTag]';
          sections.add(_RenderedSection(full: fullBuf.toString(), compact: compact));

        case FileChangeEntry(
          :final path,
          :final operation,
          :final added,
          :final removed,
          :final diff,
          :final summary,
        ):
          final headerLine =
              '### File Change ($operation): $path (+$added -$removed)';
          final compact = summary != null && summary.isNotEmpty
              ? '$headerLine — $summary'
              : headerLine;
          final fullBuf = StringBuffer(compact);
          if (diff != null && diff.trim().isNotEmpty) {
            final cappedDiff = diff.split('\n').take(80).join('\n');
            fullBuf
              ..write('\n```diff\n')
              ..write(cappedDiff)
              ..write('\n```');
          }
          sections.add(
            _RenderedSection(
              full: fullBuf.toString(),
              compact: compact == fullBuf.toString() ? null : compact,
            ),
          );

        case KernelSwitchEntry(
          :final fromKernel,
          :final toKernel,
          :final fromName,
          :final toName,
          :final account,
        ):
          final String line;
          if (fromKernel == toKernel && account != null && account.isNotEmpty) {
            final label = _kernelDisplayLabel(fromKernel, fromName);
            line = '> Switched account on $label ($account).';
          } else {
            final fromLabel = _kernelDisplayLabel(fromKernel, fromName);
            final toLabel = _kernelDisplayLabel(toKernel, toName);
            line = '> Switched kernel from $fromLabel to $toLabel.';
          }
          sections.add(_RenderedSection(full: line));
      }
    }

    if (sections.isEmpty) return null;

    final trail = _computeKernelTrail(session);
    final headerLines = <String>[
      '# Conversation Handoff Transcript',
      '',
      '- Session: `${session.sessionId}`',
      if (session.title.isNotEmpty) '- Title: ${session.title}',
      '- Active Kernel: `${session.activeKernelId}`',
      if (trail.length > 1)
        '- Kernel Trail: ${trail.map((k) => '`$k`').join(' -> ')}',
      '',
      'Conversation history exported from BaoCode session ledger for '
          'cross-kernel handoff (excluding internal thinking traces).',
    ];
    final header = headerLines.join('\n');

    return _assembleWithinBudget(
      header: header,
      sections: sections,
      maxChars: maxChars,
    );
  }

  // --- Internal index & file IO ---------------------------------------------

  Future<Map<String, BaoSessionMeta>> _loadIndex() async {
    final file = File(indexFilePath);
    if (await file.exists()) {
      try {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map && decoded['sessions'] is Map) {
            final rawMap = decoded['sessions'] as Map;
            final result = <String, BaoSessionMeta>{};
            for (final entry in rawMap.entries) {
              final parsed = BaoSessionMeta.fromJson(entry.value);
              if (parsed != null) {
                result[parsed.sessionId] = parsed;
              }
            }
            return result;
          }
        }
      } on Object {
        // Fall through to full directory scan below.
      }
    }
    return _scanAllSessions();
  }

  Future<void> _saveIndex(Map<String, BaoSessionMeta> index) async {
    final file = File(indexFilePath);
    await file.parent.create(recursive: true);
    final sortedKeys = index.keys.toList()..sort();
    final payload = {
      'version': schemaVersion,
      'sessions': {
        for (final key in sortedKeys) key: index[key]!.toJson(),
      },
    };
    final encoded = '${const JsonEncoder.withIndent('  ').convert(payload)}\n';
    await writeFileAtomically(file, encoded);
  }

  Future<BaoSessionMeta?> _resolveMetaLocked(
    String sessionId,
    Map<String, BaoSessionMeta> index,
  ) async {
    final indexed = index[sessionId];
    if (indexed != null) {
      final file = File(sessionFilePath(indexed.projectId, sessionId));
      if (await file.exists()) return indexed;
    }
    // Fallback: scan directory in case a file was added externally or index is stale.
    final scanned = await _scanAllSessions();
    index
      ..clear()
      ..addAll(scanned);
    return index[sessionId];
  }

  Future<Map<String, BaoSessionMeta>> _scanAllSessions() async {
    final root = Directory(sessionsDir);
    if (!await root.exists()) return <String, BaoSessionMeta>{};
    final result = <String, BaoSessionMeta>{};
    try {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! Directory) continue;
        await for (final child in entity.list(followLinks: false)) {
          if (child is! File || !child.path.endsWith('.jsonl')) continue;
          final loaded = await _readSessionFile(child);
          if (loaded != null) {
            result[loaded.meta.sessionId] = loaded.meta;
          }
        }
      }
    } on FileSystemException {
      // Directory unavailable; return whatever was scanned.
    }
    return result;
  }

  Future<BaoSessionData?> _readSessionFile(File file) async {
    final String raw;
    try {
      raw = await file.readAsString();
    } on FileSystemException {
      return null;
    }

    BaoSessionMeta? meta;
    final entries = <BaoSessionEntry>[];

    for (final rawLine in const LineSplitter().convert(raw)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        // Ignore truncated/corrupt trailing line cleanly.
        continue;
      }
      if (decoded is! Map) continue;
      final recordType = decoded['recordType'];
      switch (recordType) {
        case 'meta':
          final parsed = BaoSessionMeta.fromJson(decoded);
          if (parsed != null) meta = parsed;
        case 'meta_patch':
          if (meta == null) continue;
          final nextTitle = decoded['title'] is String
              ? decoded['title'] as String
              : meta.title;
          final nextKernel = decoded['activeKernelId'] is String &&
                  (decoded['activeKernelId'] as String).trim().isNotEmpty
              ? (decoded['activeKernelId'] as String).trim()
              : meta.activeKernelId;
          Map<String, String> nextRefs = meta.kernelSessionRefs;
          if (decoded['kernelSessionRefs'] is Map) {
            final rawRefs = decoded['kernelSessionRefs'] as Map;
            nextRefs = <String, String>{
              for (final e in rawRefs.entries)
                if (e.key is String &&
                    (e.key as String).trim().isNotEmpty &&
                    e.value is String &&
                    (e.value as String).trim().isNotEmpty)
                  (e.key as String).trim(): (e.value as String).trim(),
            };
          }
          final patchAt = _parseDateTime(decoded['updatedAt']);
          final updatedAt = patchAt != null && patchAt.isAfter(meta.updatedAt)
              ? patchAt
              : meta.updatedAt;
          meta = meta.copyWith(
            title: nextTitle,
            activeKernelId: nextKernel,
            kernelSessionRefs: nextRefs,
            updatedAt: updatedAt,
          );
        case 'entry':
          final parsed = BaoSessionEntry.fromJson(decoded['entry']);
          if (parsed == null) continue;
          entries.add(parsed);
          if (meta != null) {
            var updatedAt = meta.updatedAt;
            if (parsed.timestamp case final ts? when ts.isAfter(updatedAt)) {
              updatedAt = ts;
            }
            var activeKernel = meta.activeKernelId;
            if (parsed case KernelSwitchEntry(:final toKernel)) {
              activeKernel = toKernel;
            }
            meta = meta.copyWith(
              activeKernelId: activeKernel,
              updatedAt: updatedAt,
            );
          }
      }
    }

    if (meta == null) return null;
    return BaoSessionData(
      meta: meta.copyWith(entryCount: entries.length),
      entries: entries,
    );
  }

  Future<void> _pruneEmptyParent(Directory dir) async {
    try {
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup only.
    }
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final prev = _queue;
    _queue = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  static int _compareMeta(
    BaoSessionMeta a,
    BaoSessionMeta b,
    BaoSessionSort sort,
  ) => switch (sort) {
    BaoSessionSort.updatedDesc => _chainCompare([
      () => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      () => b.createdAt.toUtc().compareTo(a.createdAt.toUtc()),
      () => a.sessionId.compareTo(b.sessionId),
    ]),
    BaoSessionSort.updatedAsc => _chainCompare([
      () => a.updatedAt.toUtc().compareTo(b.updatedAt.toUtc()),
      () => a.createdAt.toUtc().compareTo(b.createdAt.toUtc()),
      () => a.sessionId.compareTo(b.sessionId),
    ]),
    BaoSessionSort.createdDesc => _chainCompare([
      () => b.createdAt.toUtc().compareTo(a.createdAt.toUtc()),
      () => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      () => a.sessionId.compareTo(b.sessionId),
    ]),
    BaoSessionSort.titleAsc => _chainCompare([
      () => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      () => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      () => a.sessionId.compareTo(b.sessionId),
    ]),
    BaoSessionSort.titleDesc => _chainCompare([
      () => b.title.toLowerCase().compareTo(a.title.toLowerCase()),
      () => b.updatedAt.toUtc().compareTo(a.updatedAt.toUtc()),
      () => a.sessionId.compareTo(b.sessionId),
    ]),
  };
}

class _RenderedSection {
  const _RenderedSection({required this.full, this.compact});

  final String full;
  final String? compact;
}

const _sectionSeparator = '\n\n---\n\n';

String _assembleWithinBudget({
  required String header,
  required List<_RenderedSection> sections,
  required int maxChars,
}) {
  String join(List<String> parts) => '$header\n\n${parts.join(_sectionSeparator)}\n';

  // Stage 0: Everything fits verbatim.
  final working = [for (final s in sections) s.full];
  final fullDoc = join(working);
  if (fullDoc.length <= maxChars) return fullDoc;

  // Stage 1: Compact verbose tool calls and file diffs oldest-first while
  // keeping all conversation turns and kernel switches intact.
  for (var i = 0; i < sections.length; i++) {
    final compact = sections[i].compact;
    if (compact == null) continue;
    working[i] = compact;
    final candidate = join(working);
    if (candidate.length <= maxChars) return candidate;
  }

  // Stage 2: Keep header + first section (bounded) + omission notice + as many
  // newest sections as fit so recent turns and latest kernel switches survive.
  final overhead = header.length + 3; // '\n\n' + trailing '\n'
  if (overhead >= maxChars) {
    return _truncateTail(working.last, maxChars);
  }
  final available = maxChars - overhead;

  if (working.length == 1) {
    final single = _truncateTail(working.single, available);
    return _clampToMaxChars('$header\n\n$single\n', maxChars);
  }

  final firstCap = max(48, available ~/ 3);
  final first = working.first.length <= firstCap
      ? working.first
      : _truncateHead(working.first, firstCap);

  final keptTail = <String>[];
  var tailBudget = available - first.length - _sectionSeparator.length;
  // Reserve room for an omission marker between first and tail.
  const markerReserve = 64;
  var remainingForTail = tailBudget - markerReserve - _sectionSeparator.length;

  for (var i = working.length - 1; i >= 1; i--) {
    final part = working[i];
    final extra = keptTail.isEmpty ? part.length : part.length + _sectionSeparator.length;
    if (extra <= remainingForTail) {
      remainingForTail -= extra;
      keptTail.add(part);
    } else {
      break;
    }
  }

  if (keptTail.isEmpty) {
    // Fit the latest section cleanly even when the budget is very small.
    final latestBudget = max(16, available - markerReserve - _sectionSeparator.length);
    final latest = _truncateTail(working.last, latestBudget);
    final dropped = working.length - 1;
    final marker = '> (... $dropped earlier entries omitted to fit budget ...)';
    final candidate = join([marker, latest]);
    if (candidate.length <= maxChars) return candidate;
    return _clampToMaxChars('$header\n\n${_truncateTail(working.last, available)}\n', maxChars);
  }

  final dropped = working.length - 1 - keptTail.length;
  final assembled = <String>[
    first,
    if (dropped > 0) '> (... $dropped earlier entries omitted to fit budget ...)',
    ...keptTail.reversed,
  ];
  final candidate = join(assembled);
  if (candidate.length <= maxChars) return candidate;

  // Stage 3: Final safety clamp if marker slightly exceeded reserved width.
  return _clampToMaxChars(
    join([
      if (dropped > 0) '> (... $dropped earlier entries omitted ...)',
      ...keptTail.reversed,
    ]),
    maxChars,
  );
}

List<String> _computeKernelTrail(BaoSessionData session) {
  final trail = <String>[];
  void push(String? id) {
    if (id == null || id.isEmpty) return;
    if (trail.isEmpty || trail.last != id) trail.add(id);
  }

  for (final entry in session.entries) {
    switch (entry) {
      case KernelSwitchEntry(:final fromKernel, :final toKernel):
        push(fromKernel);
        push(toKernel);
      default:
        push(entry.kernelId);
    }
  }
  push(session.activeKernelId);
  return trail;
}

String _kernelDisplayLabel(String id, String? name) {
  final trimmed = name?.trim();
  if (trimmed == null || trimmed.isEmpty || trimmed == id) return id;
  return '$trimmed ($id)';
}

String _truncateHead(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  if (maxChars <= 1) return text.substring(0, maxChars);
  return '${text.substring(0, maxChars - 1)}…';
}

String _truncateTail(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  if (maxChars <= 1) return text.substring(text.length - maxChars);
  return '…${text.substring(text.length - (maxChars - 1))}';
}

String _clampToMaxChars(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  return _truncateTail(text, maxChars);
}

final _systemReminderPattern = RegExp(
  r'<system-reminder>[\s\S]*?(</system-reminder>|$)',
);

String _stripSystemReminders(String text) {
  if (!text.contains('<system-r')) return text.trim();
  return text.replaceAll(_systemReminderPattern, '').trim();
}

Object? _stripBinaryBlobs(Object? value) => switch (value) {
  final Map<Object?, Object?> map => {
    for (final entry in map.entries)
      '${entry.key}': entry.key == 'data' &&
              entry.value is String &&
              (entry.value as String).length > 1024
          ? '[base64 data omitted: ${(entry.value as String).length} chars]'
          : _stripBinaryBlobs(entry.value),
  },
  final List<Object?> list => [for (final item in list) _stripBinaryBlobs(item)],
  _ => value,
};

String _encodeSafeJson(Object? value) {
  try {
    return jsonEncode(value);
  } on Object {
    return '$value';
  }
}

final _safeSegmentPattern = RegExp(r'^[A-Za-z0-9._-]+$');

String _validateSafeSegment(String value, String name) {
  final trimmed = value.trim();
  if (trimmed.isEmpty ||
      trimmed == '.' ||
      trimmed == '..' ||
      trimmed.contains('..') ||
      !_safeSegmentPattern.hasMatch(trimmed)) {
    throw ArgumentError.value(
      value,
      name,
      'must be a safe path segment ([A-Za-z0-9._-]+, no path traversal)',
    );
  }
  return trimmed;
}

String? _tryValidateSafeSegment(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty ||
      trimmed == '.' ||
      trimmed == '..' ||
      trimmed.contains('..') ||
      !_safeSegmentPattern.hasMatch(trimmed)) {
    return null;
  }
  return trimmed;
}

final Random _random = Random.secure();

String _generateSessionId(DateTime timestamp) {
  final millis = timestamp.toUtc().millisecondsSinceEpoch.toRadixString(36);
  final randA = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  final randB = _random.nextInt(1 << 16).toRadixString(16).padLeft(4, '0');
  return 'sess_${millis}_$randA$randB';
}

String _generateEntryId(DateTime timestamp) {
  final micros = timestamp.toUtc().microsecondsSinceEpoch.toRadixString(36);
  final rand = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  return 'ent_${micros}_$rand';
}

String? _stringOrNull(Object? value) {
  if (value is! String) return null;
  return _nonEmptyOrNull(value);
}

String? _nonEmptyOrNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim())?.toUtc();
}

int _chainCompare(List<int Function()> comparators) {
  for (final compare in comparators) {
    final result = compare();
    if (result != 0) return result;
  }
  return 0;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) return false;
  }
  return true;
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || !_deepEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
