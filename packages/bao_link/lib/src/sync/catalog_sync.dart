import 'dart:collection';
import 'dart:convert';

/// Logical entity scope for read watermarks and sync cursors.
///
/// Mirrors `baocode.v3.SyncStreamScope`.
enum SyncStreamScope { unspecified, session, group, bot, board, catalog }

/// Live execution status of a session in the catalog.
///
/// Mirrors `baocode.v3.SessionStatus`.
enum CatalogSessionStatus {
  unspecified,
  idle,
  running,
  needsInput,
  error,
  archived,
}

/// Static, rarely changing resource catalogs separated from hot sync deltas
/// via independent ETags.
enum StaticResourceKind {
  choices('models'),
  botPersonas('bots_persona'),
  groupRules('groups_rules'),
  projectIcons('project_icons'),
  extensions('extensions');

  const StaticResourceKind(this.wireName);

  /// Wire identifier used in `CatalogOp.etag_invalidated` and v3 proto cursors.
  final String wireName;

  static StaticResourceKind? tryParse(String key) {
    for (final kind in values) {
      if (kind.wireName == key || kind.name == key) return kind;
    }
    return null;
  }
}

/// Immutable project summary stored in the host catalog.
class CatalogProject {
  const CatalogProject({
    required this.id,
    required this.name,
    this.path = '',
    this.branch = '',
    this.pinned = false,
    this.locationUri = '',
    this.rev = 0,
  });

  final String id;
  final String name;
  final String path;
  final String branch;
  final bool pinned;
  final String locationUri;
  final int rev;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (path.isNotEmpty) 'path': path,
    if (branch.isNotEmpty) 'branch': branch,
    if (pinned) 'pinned': pinned,
    if (locationUri.isNotEmpty) 'locationUri': locationUri,
    'rev': rev,
  };

  factory CatalogProject.fromJson(Map<String, Object?> json) => CatalogProject(
    id: json['id'] as String,
    name: json['name'] as String,
    path: (json['path'] as String?) ?? '',
    branch: (json['branch'] as String?) ?? '',
    pinned: (json['pinned'] as bool?) ?? false,
    locationUri: (json['locationUri'] as String?) ?? '',
    rev: (json['rev'] as num?)?.toInt() ?? 0,
  );
}

/// Compact session row stored in the host catalog and returned by Sliding Sync.
class CatalogSessionSummary {
  const CatalogSessionSummary({
    required this.id,
    this.alias = '',
    this.projectId = '',
    required this.title,
    required this.updatedAtMs,
    this.status = CatalogSessionStatus.idle,
    this.unread = false,
    this.pinned = false,
    this.modelId = '',
    this.modeId = '',
    this.permissionMode = '',
    this.readWatermark = 0,
    this.headSeq = 0,
    this.rev = 0,
    this.lastPreview = '',
    this.botId = '',
  });

  final String id;
  final String alias;
  final String projectId;
  final String title;
  final int updatedAtMs;
  final CatalogSessionStatus status;
  final bool unread;
  final bool pinned;
  final String modelId;
  final String modeId;
  final String permissionMode;
  final int readWatermark;
  final int headSeq;
  final int rev;
  final String lastPreview;
  final String botId;

  CatalogSessionSummary copyWith({
    String? title,
    int? updatedAtMs,
    CatalogSessionStatus? status,
    bool? unread,
    bool? pinned,
    String? modelId,
    String? modeId,
    String? permissionMode,
    int? readWatermark,
    int? headSeq,
    int? rev,
    String? lastPreview,
    String? botId,
  }) {
    return CatalogSessionSummary(
      id: id,
      alias: alias,
      projectId: projectId,
      title: title ?? this.title,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      status: status ?? this.status,
      unread: unread ?? this.unread,
      pinned: pinned ?? this.pinned,
      modelId: modelId ?? this.modelId,
      modeId: modeId ?? this.modeId,
      permissionMode: permissionMode ?? this.permissionMode,
      readWatermark: readWatermark ?? this.readWatermark,
      headSeq: headSeq ?? this.headSeq,
      rev: rev ?? this.rev,
      lastPreview: lastPreview ?? this.lastPreview,
      botId: botId ?? this.botId,
    );
  }

  /// Priority rank used by Sliding Sync so active/unread sessions always
  /// appear on the first screen.
  int get slidingPriority {
    if (status == CatalogSessionStatus.running ||
        status == CatalogSessionStatus.needsInput) {
      return 0;
    }
    if (unread) return 1;
    if (pinned) return 2;
    if (status == CatalogSessionStatus.error) return 3;
    if (status == CatalogSessionStatus.archived) return 5;
    return 4;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    if (alias.isNotEmpty) 'alias': alias,
    if (projectId.isNotEmpty) 'projectId': projectId,
    'title': title,
    'updatedAtMs': updatedAtMs,
    'status': status.name,
    if (unread) 'unread': unread,
    if (pinned) 'pinned': pinned,
    if (modelId.isNotEmpty) 'modelId': modelId,
    if (modeId.isNotEmpty) 'modeId': modeId,
    if (permissionMode.isNotEmpty) 'permissionMode': permissionMode,
    if (readWatermark > 0) 'readWatermark': readWatermark,
    if (headSeq > 0) 'headSeq': headSeq,
    if (rev > 0) 'rev': rev,
    if (lastPreview.isNotEmpty) 'lastPreview': lastPreview,
    if (botId.isNotEmpty) 'botId': botId,
  };

  factory CatalogSessionSummary.fromJson(Map<String, Object?> json) {
    final statusName = json['status'] as String?;
    return CatalogSessionSummary(
      id: json['id'] as String,
      alias: (json['alias'] as String?) ?? '',
      projectId: (json['projectId'] as String?) ?? '',
      title: json['title'] as String,
      updatedAtMs: (json['updatedAtMs'] as num).toInt(),
      status: CatalogSessionStatus.values.firstWhere(
        (s) => s.name == statusName,
        orElse: () => CatalogSessionStatus.idle,
      ),
      unread: (json['unread'] as bool?) ?? false,
      pinned: (json['pinned'] as bool?) ?? false,
      modelId: (json['modelId'] as String?) ?? '',
      modeId: (json['modeId'] as String?) ?? '',
      permissionMode: (json['permissionMode'] as String?) ?? '',
      readWatermark: (json['readWatermark'] as num?)?.toInt() ?? 0,
      headSeq: (json['headSeq'] as num?)?.toInt() ?? 0,
      rev: (json['rev'] as num?)?.toInt() ?? 0,
      lastPreview: (json['lastPreview'] as String?) ?? '',
      botId: (json['botId'] as String?) ?? '',
    );
  }
}

/// Compact runtime bot entry stored in the host catalog.
class CatalogBotSummary {
  const CatalogBotSummary({
    required this.id,
    required this.name,
    this.sessionId = '',
    this.status = 'idle',
    this.unread = 0,
    this.lastLine = '',
    this.updatedAtMs = 0,
    this.personaEtag = '',
    this.rev = 0,
  });

  final String id;
  final String name;
  final String sessionId;
  final String status;
  final int unread;
  final String lastLine;
  final int updatedAtMs;
  final String personaEtag;
  final int rev;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (sessionId.isNotEmpty) 'sessionId': sessionId,
    'status': status,
    if (unread > 0) 'unread': unread,
    if (lastLine.isNotEmpty) 'lastLine': lastLine,
    if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
    if (personaEtag.isNotEmpty) 'personaEtag': personaEtag,
    if (rev > 0) 'rev': rev,
  };

  factory CatalogBotSummary.fromJson(Map<String, Object?> json) =>
      CatalogBotSummary(
        id: json['id'] as String,
        name: json['name'] as String,
        sessionId: (json['sessionId'] as String?) ?? '',
        status: (json['status'] as String?) ?? 'idle',
        unread: (json['unread'] as num?)?.toInt() ?? 0,
        lastLine: (json['lastLine'] as String?) ?? '',
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        personaEtag: (json['personaEtag'] as String?) ?? '',
        rev: (json['rev'] as num?)?.toInt() ?? 0,
      );
}

/// Compact runtime group chat entry stored in the host catalog.
class CatalogGroupSummary {
  const CatalogGroupSummary({
    required this.id,
    required this.name,
    this.memberBotIds = const [],
    this.unread = 0,
    this.readWatermark = 0,
    this.headSeq = 0,
    this.updatedAtMs = 0,
    this.rulesEtag = '',
    this.rev = 0,
  });

  final String id;
  final String name;
  final List<String> memberBotIds;
  final int unread;
  final int readWatermark;
  final int headSeq;
  final int updatedAtMs;
  final String rulesEtag;
  final int rev;

  CatalogGroupSummary copyWith({
    int? readWatermark,
    int? headSeq,
    int? unread,
    int? updatedAtMs,
    int? rev,
  }) => CatalogGroupSummary(
    id: id,
    name: name,
    memberBotIds: memberBotIds,
    unread: unread ?? this.unread,
    readWatermark: readWatermark ?? this.readWatermark,
    headSeq: headSeq ?? this.headSeq,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    rulesEtag: rulesEtag,
    rev: rev ?? this.rev,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (memberBotIds.isNotEmpty) 'memberBotIds': memberBotIds,
    if (unread > 0) 'unread': unread,
    if (readWatermark > 0) 'readWatermark': readWatermark,
    if (headSeq > 0) 'headSeq': headSeq,
    if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
    if (rulesEtag.isNotEmpty) 'rulesEtag': rulesEtag,
    if (rev > 0) 'rev': rev,
  };

  factory CatalogGroupSummary.fromJson(Map<String, Object?> json) =>
      CatalogGroupSummary(
        id: json['id'] as String,
        name: json['name'] as String,
        memberBotIds:
            (json['memberBotIds'] as List<Object?>?)?.cast<String>().toList() ??
            const [],
        unread: (json['unread'] as num?)?.toInt() ?? 0,
        readWatermark: (json['readWatermark'] as num?)?.toInt() ?? 0,
        headSeq: (json['headSeq'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        rulesEtag: (json['rulesEtag'] as String?) ?? '',
        rev: (json['rev'] as num?)?.toInt() ?? 0,
      );
}

/// Compact orchestrator board metadata registered in the host catalog.
class CatalogBoardSummary {
  const CatalogBoardSummary({
    required this.boardKey,
    this.sessionId = '',
    this.title = '',
    this.headSeq = 0,
    this.updatedAtMs = 0,
    this.active = true,
  });

  final String boardKey;
  final String sessionId;
  final String title;
  final int headSeq;
  final int updatedAtMs;
  final bool active;

  Map<String, Object?> toJson() => {
    'boardKey': boardKey,
    if (sessionId.isNotEmpty) 'sessionId': sessionId,
    if (title.isNotEmpty) 'title': title,
    if (headSeq > 0) 'headSeq': headSeq,
    if (updatedAtMs > 0) 'updatedAtMs': updatedAtMs,
    'active': active,
  };

  factory CatalogBoardSummary.fromJson(Map<String, Object?> json) =>
      CatalogBoardSummary(
        boardKey: json['boardKey'] as String,
        sessionId: (json['sessionId'] as String?) ?? '',
        title: (json['title'] as String?) ?? '',
        headSeq: (json['headSeq'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        active: (json['active'] as bool?) ?? true,
      );
}

/// Screen-sharing capability snapshot included in catalog sync.
class CatalogScreenCapability {
  const CatalogScreenCapability({
    this.enabled = false,
    this.canControl = false,
    this.permissionScreen = false,
    this.permissionInput = false,
    this.viewing = false,
  });

  final bool enabled;
  final bool canControl;
  final bool permissionScreen;
  final bool permissionInput;
  final bool viewing;

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'canControl': canControl,
    'permissionScreen': permissionScreen,
    'permissionInput': permissionInput,
    'viewing': viewing,
  };

  factory CatalogScreenCapability.fromJson(Map<String, Object?> json) =>
      CatalogScreenCapability(
        enabled: (json['enabled'] as bool?) ?? false,
        canControl: (json['canControl'] as bool?) ?? false,
        permissionScreen: (json['permissionScreen'] as bool?) ?? false,
        permissionInput: (json['permissionInput'] as bool?) ?? false,
        viewing: (json['viewing'] as bool?) ?? false,
      );
}

/// Read-progress tuple carried inside `CatalogOp.readWatermark`.
class CatalogReadWatermark {
  const CatalogReadWatermark({
    required this.scope,
    required this.streamId,
    required this.watermarkSeq,
  });

  final SyncStreamScope scope;
  final String streamId;
  final int watermarkSeq;

  Map<String, Object?> toJson() => {
    'scope': scope.name,
    'streamId': streamId,
    'watermarkSeq': watermarkSeq,
  };

  factory CatalogReadWatermark.fromJson(Map<String, Object?> json) =>
      CatalogReadWatermark(
        scope: SyncStreamScope.values.firstWhere(
          (s) => s.name == json['scope'],
          orElse: () => SyncStreamScope.unspecified,
        ),
        streamId: json['streamId'] as String,
        watermarkSeq: (json['watermarkSeq'] as num).toInt(),
      );
}

/// Discriminator for entries in the `(epoch, catalogSeq)` change ring buffer.
enum CatalogOpKind {
  projectUpsert,
  projectRemove,
  sessionUpsert,
  sessionRemove,
  botUpsert,
  botRemove,
  groupUpsert,
  groupRemove,
  boardUpsert,
  boardRemove,
  screenCapability,
  readWatermark,
  etagInvalidated,
}

/// Single immutable mutation stored in [CatalogSyncLog].
class CatalogOp {
  const CatalogOp({
    required this.catalogSeq,
    required this.tsMs,
    required this.kind,
    this.project,
    this.session,
    this.bot,
    this.group,
    this.board,
    this.removeId,
    this.screenCapability,
    this.readWatermark,
    this.invalidatedEtagKey,
  });

  final int catalogSeq;
  final int tsMs;
  final CatalogOpKind kind;
  final CatalogProject? project;
  final CatalogSessionSummary? session;
  final CatalogBotSummary? bot;
  final CatalogGroupSummary? group;
  final CatalogBoardSummary? board;
  final String? removeId;
  final CatalogScreenCapability? screenCapability;
  final CatalogReadWatermark? readWatermark;
  final String? invalidatedEtagKey;

  Map<String, Object?> toJson() => {
    'seq': catalogSeq,
    'ts': tsMs,
    'k': kind.name,
    if (project != null) 'p': project!.toJson(),
    if (session != null) 's': session!.toJson(),
    if (bot != null) 'b': bot!.toJson(),
    if (group != null) 'g': group!.toJson(),
    if (board != null) 'bd': board!.toJson(),
    if (removeId != null) 'id': removeId,
    if (screenCapability != null) 'sc': screenCapability!.toJson(),
    if (readWatermark != null) 'rw': readWatermark!.toJson(),
    if (invalidatedEtagKey != null) 'etag': invalidatedEtagKey,
  };

  factory CatalogOp.fromJson(Map<String, Object?> json) {
    final kind = CatalogOpKind.values.byName(json['k'] as String);
    return CatalogOp(
      catalogSeq: (json['seq'] as num).toInt(),
      tsMs: (json['ts'] as num).toInt(),
      kind: kind,
      project: json['p'] is Map<String, Object?>
          ? CatalogProject.fromJson(json['p'] as Map<String, Object?>)
          : null,
      session: json['s'] is Map<String, Object?>
          ? CatalogSessionSummary.fromJson(json['s'] as Map<String, Object?>)
          : null,
      bot: json['b'] is Map<String, Object?>
          ? CatalogBotSummary.fromJson(json['b'] as Map<String, Object?>)
          : null,
      group: json['g'] is Map<String, Object?>
          ? CatalogGroupSummary.fromJson(json['g'] as Map<String, Object?>)
          : null,
      board: json['bd'] is Map<String, Object?>
          ? CatalogBoardSummary.fromJson(json['bd'] as Map<String, Object?>)
          : null,
      removeId: json['id'] as String?,
      screenCapability: json['sc'] is Map<String, Object?>
          ? CatalogScreenCapability.fromJson(json['sc'] as Map<String, Object?>)
          : null,
      readWatermark: json['rw'] is Map<String, Object?>
          ? CatalogReadWatermark.fromJson(json['rw'] as Map<String, Object?>)
          : null,
      invalidatedEtagKey: json['etag'] as String?,
    );
  }
}

/// Contiguous incremental catalog delta after a client's `(epoch, catalogSeq)`.
class CatalogDelta {
  const CatalogDelta({
    required this.epoch,
    required this.fromSeq,
    required this.toSeq,
    required this.ops,
    this.hasMore = false,
    this.changedEtags = const {},
  });

  final int epoch;
  final int fromSeq;
  final int toSeq;
  final List<CatalogOp> ops;
  final bool hasMore;

  /// Only static resource keys whose ETag differs from what the client sent.
  final Map<String, String> changedEtags;

  Map<String, Object?> toJson() => {
    'epoch': epoch,
    'fromSeq': fromSeq,
    'toSeq': toSeq,
    'ops': [for (final op in ops) op.toJson()],
    if (hasMore) 'hasMore': hasMore,
    if (changedEtags.isNotEmpty) 'changedEtags': changedEtags,
  };
}

/// Stable keyset position for deterministic Sliding Sync pagination.
///
/// Prevents duplicate or skipped sessions when items are inserted, deleted, or
/// reprioritized between page requests.
class SlidingSyncPosition implements Comparable<SlidingSyncPosition> {
  const SlidingSyncPosition({
    required this.priority,
    required this.updatedAtMs,
    required this.id,
  });

  factory SlidingSyncPosition.fromSession(CatalogSessionSummary session) =>
      SlidingSyncPosition(
        priority: session.slidingPriority,
        updatedAtMs: session.updatedAtMs,
        id: session.id,
      );

  final int priority;
  final int updatedAtMs;
  final String id;

  @override
  int compareTo(SlidingSyncPosition other) {
    final p = priority.compareTo(other.priority);
    if (p != 0) return p;
    final t = other.updatedAtMs.compareTo(updatedAtMs);
    if (t != 0) return t;
    return id.compareTo(other.id);
  }

  Map<String, Object?> toJson() => {
    'priority': priority,
    'updatedAtMs': updatedAtMs,
    'id': id,
  };

  factory SlidingSyncPosition.fromJson(Map<String, Object?> json) =>
      SlidingSyncPosition(
        priority: (json['priority'] as num).toInt(),
        updatedAtMs: (json['updatedAtMs'] as num).toInt(),
        id: json['id'] as String,
      );
}

/// Pagination cursor returned alongside a [SlidingSyncWindow].
class SlidingSyncCursor {
  const SlidingSyncCursor({
    required this.epoch,
    required this.catalogSeq,
    required this.startIndex,
    required this.nextIndex,
    required this.totalSessions,
    required this.hasMore,
    this.afterPosition,
  });

  final int epoch;
  final int catalogSeq;
  final int startIndex;
  final int nextIndex;
  final int totalSessions;
  final bool hasMore;

  /// Keyset cursor pointing to the last session returned on this page.
  final SlidingSyncPosition? afterPosition;

  Map<String, Object?> toJson() => {
    'epoch': epoch,
    'catalogSeq': catalogSeq,
    'startIndex': startIndex,
    'nextIndex': nextIndex,
    'totalSessions': totalSessions,
    'hasMore': hasMore,
    if (afterPosition != null) 'afterPosition': afterPosition!.toJson(),
  };
}

/// Top-N viewport snapshot returned on cold start or expired cursor fallback.
class SlidingSyncWindow {
  const SlidingSyncWindow({
    required this.epoch,
    required this.catalogSeq,
    required this.totalSessions,
    required this.unreadSessions,
    required this.runningSessions,
    required this.sessions,
    required this.projects,
    required this.bots,
    required this.groups,
    required this.boards,
    required this.etags,
    required this.changedEtags,
    required this.cursor,
    this.screenCapability,
  });

  final int epoch;
  final int catalogSeq;
  final int totalSessions;
  final int unreadSessions;
  final int runningSessions;
  final List<CatalogSessionSummary> sessions;
  final List<CatalogProject> projects;
  final List<CatalogBotSummary> bots;
  final List<CatalogGroupSummary> groups;
  final List<CatalogBoardSummary> boards;
  final CatalogScreenCapability? screenCapability;

  /// Full current ETag map on the host.
  final Map<String, String> etags;

  /// Subset of [etags] that differ from what the client presented.
  final Map<String, String> changedEtags;

  /// Pagination cursor for fetching additional historical sessions.
  final SlidingSyncCursor cursor;

  Map<String, Object?> toJson() => {
    'epoch': epoch,
    'catalogSeq': catalogSeq,
    'totalSessions': totalSessions,
    'unreadSessions': unreadSessions,
    'runningSessions': runningSessions,
    'sessions': [for (final s in sessions) s.toJson()],
    'projects': [for (final p in projects) p.toJson()],
    'bots': [for (final b in bots) b.toJson()],
    'groups': [for (final g in groups) g.toJson()],
    'boards': [for (final bd in boards) bd.toJson()],
    if (screenCapability != null)
      'screenCapability': screenCapability!.toJson(),
    'etags': etags,
    if (changedEtags.isNotEmpty) 'changedEtags': changedEtags,
    'cursor': cursor.toJson(),
  };
}

/// Discriminated response returned by [CatalogSyncLog.syncSince].
sealed class CatalogSyncResult {
  const CatalogSyncResult();

  int get epoch;
  int get catalogSeq;
  Map<String, String> get changedEtags;
}

/// Returned when the client's `(epoch, seq)` cursor is inside the ring window.
final class CatalogDeltaResult extends CatalogSyncResult {
  const CatalogDeltaResult(this.delta);

  final CatalogDelta delta;

  @override
  int get epoch => delta.epoch;

  @override
  int get catalogSeq => delta.toSeq;

  @override
  Map<String, String> get changedEtags => delta.changedEtags;
}

/// Returned on cold start, epoch mismatch, or cursor evicted from the ring.
final class CatalogSlidingWindowResult extends CatalogSyncResult {
  const CatalogSlidingWindowResult(this.window);

  final SlidingSyncWindow window;

  @override
  int get epoch => window.epoch;

  @override
  int get catalogSeq => window.catalogSeq;

  @override
  Map<String, String> get changedEtags => window.changedEtags;
}

/// Versioned registry of large static resource catalogs keyed by ETag.
///
/// Covers `choices`, `botPersonas`, `groupRules`, `projectIcons`, and
/// `extensions` so hot sync responses carry only changed ETags.
class StaticEtagRegistry {
  StaticEtagRegistry({Map<String, String>? initialEtags}) {
    for (final kind in StaticResourceKind.values) {
      final key = kind.wireName;
      _etags[key] = initialEtags?[key] ?? '';
    }
    if (initialEtags != null) {
      for (final entry in initialEtags.entries) {
        final canonical =
            StaticResourceKind.tryParse(entry.key)?.wireName ?? entry.key;
        _etags[canonical] = entry.value;
      }
    }
  }

  final Map<String, String> _etags = {};
  final Map<String, Object?> _payloads = {};

  static String _canonicalKey(String key) =>
      StaticResourceKind.tryParse(key)?.wireName ?? key;

  /// Current immutable snapshot of all registered ETags (using wire names).
  Map<String, String> get etags => Map.unmodifiable(_etags);

  /// Returns the current ETag for [kind], or empty string if unset.
  String etagFor(StaticResourceKind kind) => _etags[kind.wireName] ?? '';

  /// Returns the current ETag for a key (wire name or enum name).
  String etagForKey(String key) => _etags[_canonicalKey(key)] ?? '';

  /// Returns the cached payload object associated with [kind], if provided.
  Object? payloadFor(StaticResourceKind kind) => _payloads[kind.wireName];

  /// Registers or updates the ETag (and optional payload) for [key].
  ///
  /// When the ETag changes and no new [payload] is supplied, any stale cached
  /// payload for [key] is cleared so callers never read mismatched data.
  ///
  /// Returns `true` if the ETag changed.
  bool update(String key, String etag, {Object? payload}) {
    final canonical = _canonicalKey(key);
    final changed = _etags[canonical] != etag;
    _etags[canonical] = etag;
    if (payload != null) {
      _payloads[canonical] = payload;
    } else if (changed) {
      _payloads.remove(canonical);
    }
    return changed;
  }

  /// Registers or updates the ETag (and optional payload) for [kind].
  bool updateKind(StaticResourceKind kind, String etag, {Object? payload}) =>
      update(kind.wireName, etag, payload: payload);

  /// Compares [clientEtags] against the host's registry and returns only
  /// entries whose ETag differs between host and client.
  ///
  /// When the host clears an ETag to empty string, clients holding a previous
  /// non-empty ETag still receive the empty value so they invalidate locally.
  ///
  /// Client keys may be either wire names (e.g. `"models"`) or enum names
  /// (e.g. `"choices"`).
  Map<String, String> diff(Map<String, String> clientEtags) {
    final normalizedClient = <String, String>{
      for (final entry in clientEtags.entries)
        _canonicalKey(entry.key): entry.value,
    };
    final changed = <String, String>{};
    for (final entry in _etags.entries) {
      final hostTag = entry.value;
      final clientTag = normalizedClient[entry.key] ?? '';
      if (hostTag == clientTag) continue;
      if (hostTag.isEmpty && clientTag.isEmpty) continue;
      changed[entry.key] = hostTag;
    }
    return changed;
  }
}

/// Host-side persistent-friendly `(epoch, catalogSeq)` incremental catalog
/// engine backed by a bounded ring buffer of [CatalogOp] entries.
///
/// - Normal restarts restore the snapshot and keep [epoch] unchanged.
/// - Destructive resets call [reset], incrementing [epoch] and forcing clients
///   to fall back cleanly to Sliding Sync.
class CatalogSyncLog {
  CatalogSyncLog({
    int initialEpoch = 1,
    this.maxRingSize = defaultRingSize,
    StaticEtagRegistry? etagRegistry,
    int Function()? nowMs,
  }) : assert(initialEpoch > 0, 'epoch must be positive'),
       assert(maxRingSize > 0, 'maxRingSize must be positive'),
       _epoch = initialEpoch,
       _etags = etagRegistry ?? StaticEtagRegistry(),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// Default change ring capacity required by protocol v3.
  static const int defaultRingSize = 5000;

  /// Default Top-N window size returned on cold start or cursor overflow.
  static const int defaultWindowSize = 30;

  final int maxRingSize;
  final StaticEtagRegistry _etags;
  final int Function() _nowMs;

  int _epoch;
  int _catalogSeq = 0;

  final Queue<CatalogOp> _ring = Queue<CatalogOp>();

  final Map<String, CatalogProject> _projects = {};
  final Map<String, CatalogSessionSummary> _sessions = {};
  final Map<String, CatalogBotSummary> _bots = {};
  final Map<String, CatalogGroupSummary> _groups = {};
  final Map<String, CatalogBoardSummary> _boards = {};
  final Map<String, int> _readWatermarks = {};
  CatalogScreenCapability? _screenCapability;

  /// Persistent epoch. Unchanged on normal restart; bumped only on [reset].
  int get epoch => _epoch;

  /// Monotonically increasing sequence number of the latest [CatalogOp].
  int get catalogSeq => _catalogSeq;

  /// Number of operations currently retained in the ring buffer.
  int get ringLength => _ring.length;

  /// Earliest sequence currently retained in the ring buffer, or `0` if empty.
  int get oldestRetainedSeq => _ring.isEmpty ? 0 : _ring.first.catalogSeq;

  /// Registry tracking ETags for large static resources.
  StaticEtagRegistry get etagRegistry => _etags;

  /// Unmodifiable snapshot of current sessions keyed by ID.
  Map<String, CatalogSessionSummary> get sessions =>
      Map.unmodifiable(_sessions);

  /// Unmodifiable snapshot of current projects keyed by ID.
  Map<String, CatalogProject> get projects => Map.unmodifiable(_projects);

  /// Unmodifiable snapshot of current bots keyed by ID.
  Map<String, CatalogBotSummary> get bots => Map.unmodifiable(_bots);

  /// Unmodifiable snapshot of current groups keyed by ID.
  Map<String, CatalogGroupSummary> get groups => Map.unmodifiable(_groups);

  /// Unmodifiable snapshot of current orchestrator boards keyed by `boardKey`.
  Map<String, CatalogBoardSummary> get boards => Map.unmodifiable(_boards);

  /// Resets the catalog log (e.g. after destructive storage wipe).
  ///
  /// Bumps [epoch], resets [catalogSeq] to `0`, and clears all entities and
  /// retained ring entries.
  void reset() {
    _epoch += 1;
    _catalogSeq = 0;
    _ring.clear();
    _projects.clear();
    _sessions.clear();
    _bots.clear();
    _groups.clear();
    _boards.clear();
    _readWatermarks.clear();
    _screenCapability = null;
  }

  CatalogOp _append(CatalogOp Function(int seq, int tsMs) build, {int? tsMs}) {
    final seq = ++_catalogSeq;
    final op = build(seq, tsMs ?? _nowMs());
    _ring.addLast(op);
    while (_ring.length > maxRingSize) {
      _ring.removeFirst();
    }
    return op;
  }

  CatalogOp upsertProject(CatalogProject project, {int? tsMs}) {
    _projects[project.id] = project;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.projectUpsert,
        project: project,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp? removeProject(String projectId, {int? tsMs}) {
    if (_projects.remove(projectId) == null) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.projectRemove,
        removeId: projectId,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp upsertSession(CatalogSessionSummary session, {int? tsMs}) {
    _sessions[session.id] = session;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.sessionUpsert,
        session: session,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp? removeSession(String sessionId, {int? tsMs}) {
    if (_sessions.remove(sessionId) == null) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.sessionRemove,
        removeId: sessionId,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp upsertBot(CatalogBotSummary bot, {int? tsMs}) {
    _bots[bot.id] = bot;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.botUpsert,
        bot: bot,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp? removeBot(String botId, {int? tsMs}) {
    if (_bots.remove(botId) == null) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.botRemove,
        removeId: botId,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp upsertGroup(CatalogGroupSummary group, {int? tsMs}) {
    _groups[group.id] = group;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.groupUpsert,
        group: group,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp? removeGroup(String groupId, {int? tsMs}) {
    if (_groups.remove(groupId) == null) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.groupRemove,
        removeId: groupId,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp upsertBoard(CatalogBoardSummary board, {int? tsMs}) {
    _boards[board.boardKey] = board;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.boardUpsert,
        board: board,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp? removeBoard(String boardKey, {int? tsMs}) {
    if (_boards.remove(boardKey) == null) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.boardRemove,
        removeId: boardKey,
      ),
      tsMs: tsMs,
    );
  }

  CatalogOp updateScreenCapability(
    CatalogScreenCapability capability, {
    int? tsMs,
  }) {
    _screenCapability = capability;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.screenCapability,
        screenCapability: capability,
      ),
      tsMs: tsMs,
    );
  }

  static String _watermarkKey(SyncStreamScope scope, String streamId) =>
      '${scope.name}\x00$streamId';

  /// Records a monotonically advancing read watermark inside the catalog log.
  ///
  /// Enforces monotonic deduplication for every scope and entity (including
  /// boards, bots, catalog, and sessions/groups not currently loaded).
  /// Returns `null` if [watermarkSeq] does not advance the known watermark.
  CatalogOp? recordReadWatermark({
    required SyncStreamScope scope,
    required String streamId,
    required int watermarkSeq,
    int? tsMs,
  }) {
    final key = _watermarkKey(scope, streamId);
    var currentWatermark = _readWatermarks[key] ?? 0;

    if (scope == SyncStreamScope.session) {
      final current = _sessions[streamId];
      if (current != null) {
        if (current.readWatermark > currentWatermark) {
          currentWatermark = current.readWatermark;
        }
        if (watermarkSeq <= currentWatermark) return null;
        _sessions[streamId] = current.copyWith(readWatermark: watermarkSeq);
      } else if (watermarkSeq <= currentWatermark) {
        return null;
      }
    } else if (scope == SyncStreamScope.group) {
      final current = _groups[streamId];
      if (current != null) {
        if (current.readWatermark > currentWatermark) {
          currentWatermark = current.readWatermark;
        }
        if (watermarkSeq <= currentWatermark) return null;
        _groups[streamId] = current.copyWith(readWatermark: watermarkSeq);
      } else if (watermarkSeq <= currentWatermark) {
        return null;
      }
    } else if (watermarkSeq <= currentWatermark) {
      return null;
    }

    _readWatermarks[key] = watermarkSeq;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.readWatermark,
        readWatermark: CatalogReadWatermark(
          scope: scope,
          streamId: streamId,
          watermarkSeq: watermarkSeq,
        ),
      ),
      tsMs: tsMs,
    );
  }

  /// Updates the ETag for a static resource and emits an `etagInvalidated`
  /// [CatalogOp] when the ETag actually changes.
  CatalogOp? invalidateStaticResource(
    StaticResourceKind kind,
    String newEtag, {
    Object? payload,
    int? tsMs,
  }) {
    final changed = _etags.updateKind(kind, newEtag, payload: payload);
    if (!changed) return null;
    return _append(
      (seq, ts) => CatalogOp(
        catalogSeq: seq,
        tsMs: ts,
        kind: CatalogOpKind.etagInvalidated,
        invalidatedEtagKey: kind.wireName,
      ),
      tsMs: tsMs,
    );
  }

  /// Whether [clientEpoch] and [clientSeq] can be served incrementally from
  /// the retained ring buffer without falling back to Sliding Sync.
  bool canServeDelta(int clientEpoch, int clientSeq) {
    if (clientEpoch != _epoch || clientSeq < 0 || clientSeq > _catalogSeq) {
      return false;
    }
    if (clientSeq == _catalogSeq) return true;
    if (_ring.isEmpty) return false;
    return clientSeq >= _ring.first.catalogSeq - 1;
  }

  /// Computes either an incremental [CatalogDeltaResult] (when the client
  /// cursor is inside the retained ring window) or a bounded Top-N
  /// [CatalogSlidingWindowResult] (cold start, epoch mismatch, or overflow).
  ///
  /// Only static resource ETags that differ from [clientEtags] are included
  /// in `changedEtags`.
  CatalogSyncResult syncSince({
    required int clientEpoch,
    required int clientSeq,
    Map<String, String> clientEtags = const {},
    int windowSize = defaultWindowSize,
    int startIndex = 0,
    SlidingSyncPosition? afterPosition,
    String? projectIdFilter,
    Set<CatalogSessionStatus>? statusFilter,
    int maxDeltaOps = 256,
    int? maxDeltaBytes,
  }) {
    assert(windowSize > 0, 'windowSize must be positive');
    assert(maxDeltaOps > 0, 'maxDeltaOps must be positive');

    final changedEtags = _etags.diff(clientEtags);

    if (canServeDelta(clientEpoch, clientSeq)) {
      if (clientSeq == _catalogSeq) {
        return CatalogDeltaResult(
          CatalogDelta(
            epoch: _epoch,
            fromSeq: clientSeq,
            toSeq: _catalogSeq,
            ops: const [],
            changedEtags: changedEtags,
          ),
        );
      }

      final ops = <CatalogOp>[];
      var hasMore = false;
      var encodedBytes = 0;

      for (final op in _ring) {
        if (op.catalogSeq <= clientSeq) continue;
        if (ops.length >= maxDeltaOps) {
          hasMore = true;
          break;
        }
        if (maxDeltaBytes != null) {
          final opBytes = utf8.encode(jsonEncode(op.toJson())).length;
          if (ops.isNotEmpty && encodedBytes + opBytes > maxDeltaBytes) {
            hasMore = true;
            break;
          }
          encodedBytes += opBytes;
        }
        ops.add(op);
      }

      final toSeq = ops.isEmpty ? clientSeq : ops.last.catalogSeq;
      return CatalogDeltaResult(
        CatalogDelta(
          epoch: _epoch,
          fromSeq: clientSeq,
          toSeq: toSeq,
          ops: List.unmodifiable(ops),
          hasMore: hasMore,
          changedEtags: changedEtags,
        ),
      );
    }

    return CatalogSlidingWindowResult(
      buildSlidingWindow(
        windowSize: windowSize,
        startIndex: startIndex,
        afterPosition: afterPosition,
        knownEpoch: clientEpoch,
        projectIdFilter: projectIdFilter,
        statusFilter: statusFilter,
        changedEtags: changedEtags,
      ),
    );
  }

  /// Builds a prioritized Top-N viewport slice for Matrix-style Sliding Sync.
  ///
  /// Sessions are ordered by: running / needsInput first, then unread, then
  /// pinned, then error, then idle, then archived; ties break by newest
  /// `updatedAtMs` descending and then `id` ascending.
  ///
  /// Prefer passing [afterPosition] (and [knownEpoch]) for deterministic
  /// keyset pagination that never duplicates or skips sessions when rows are
  /// inserted, removed, or reprioritized between page fetches.
  SlidingSyncWindow buildSlidingWindow({
    int windowSize = defaultWindowSize,
    int startIndex = 0,
    SlidingSyncPosition? afterPosition,
    int? knownEpoch,
    String? projectIdFilter,
    Set<CatalogSessionStatus>? statusFilter,
    Map<String, String> clientEtags = const {},
    Map<String, String>? changedEtags,
  }) {
    assert(windowSize > 0, 'windowSize must be positive');
    final safeStart = startIndex < 0 ? 0 : startIndex;
    final useKeyset =
        afterPosition != null && (knownEpoch == null || knownEpoch == _epoch);

    final filtered = <CatalogSessionSummary>[];
    var unreadCount = 0;
    var runningCount = 0;

    for (final session in _sessions.values) {
      if (projectIdFilter != null &&
          projectIdFilter.isNotEmpty &&
          session.projectId != projectIdFilter) {
        continue;
      }
      if (statusFilter != null &&
          statusFilter.isNotEmpty &&
          !statusFilter.contains(session.status)) {
        continue;
      }
      filtered.add(session);
      if (session.unread) unreadCount += 1;
      if (session.status == CatalogSessionStatus.running ||
          session.status == CatalogSessionStatus.needsInput) {
        runningCount += 1;
      }
    }

    filtered.sort(
      (a, b) =>
          SlidingSyncPosition.fromSession(a)
              .compareTo(SlidingSyncPosition.fromSession(b)),
    );

    final total = filtered.length;
    int resolvedStart;
    List<CatalogSessionSummary> remaining;

    if (useKeyset) {
      var firstAfter = 0;
      while (firstAfter < total &&
          SlidingSyncPosition.fromSession(filtered[firstAfter])
                  .compareTo(afterPosition) <=
              0) {
        firstAfter += 1;
      }
      resolvedStart = firstAfter;
      remaining = filtered.sublist(firstAfter);
    } else {
      final epochMismatch = knownEpoch != null && knownEpoch != _epoch;
      final effectiveStart = epochMismatch ? 0 : safeStart;
      resolvedStart = effectiveStart > total ? total : effectiveStart;
      remaining = filtered.sublist(resolvedStart);
    }

    final takeCount = remaining.length > windowSize
        ? windowSize
        : remaining.length;
    final slice = List<CatalogSessionSummary>.unmodifiable(
      remaining.sublist(0, takeCount),
    );
    final nextIndex = resolvedStart + takeCount;
    final nextCursorPosition = slice.isNotEmpty
        ? SlidingSyncPosition.fromSession(slice.last)
        : afterPosition;

    final includeSidecars = resolvedStart == 0 && !useKeyset;
    final resolvedChangedEtags = changedEtags ?? _etags.diff(clientEtags);

    return SlidingSyncWindow(
      epoch: _epoch,
      catalogSeq: _catalogSeq,
      totalSessions: total,
      unreadSessions: unreadCount,
      runningSessions: runningCount,
      sessions: slice,
      projects: includeSidecars
          ? List.unmodifiable(_projects.values)
          : const [],
      bots: includeSidecars ? List.unmodifiable(_bots.values) : const [],
      groups: includeSidecars ? List.unmodifiable(_groups.values) : const [],
      boards: includeSidecars ? List.unmodifiable(_boards.values) : const [],
      screenCapability: includeSidecars ? _screenCapability : null,
      etags: _etags.etags,
      changedEtags: resolvedChangedEtags,
      cursor: SlidingSyncCursor(
        epoch: _epoch,
        catalogSeq: _catalogSeq,
        startIndex: resolvedStart,
        nextIndex: nextIndex,
        totalSessions: total,
        hasMore: nextIndex < total,
        afterPosition: nextCursorPosition,
      ),
    );
  }

  /// Exports a JSON-serializable snapshot so normal host restarts preserve
  /// [epoch], [catalogSeq], entities, static ETags, watermarks, and ring.
  Map<String, Object?> exportSnapshot() => {
    'epoch': _epoch,
    'catalogSeq': _catalogSeq,
    'maxRingSize': maxRingSize,
    'etags': _etags.etags,
    'projects': [for (final p in _projects.values) p.toJson()],
    'sessions': [for (final s in _sessions.values) s.toJson()],
    'bots': [for (final b in _bots.values) b.toJson()],
    'groups': [for (final g in _groups.values) g.toJson()],
    'boards': [for (final bd in _boards.values) bd.toJson()],
    'readWatermarks': Map<String, int>.from(_readWatermarks),
    if (_screenCapability != null)
      'screenCapability': _screenCapability!.toJson(),
    'ring': [for (final op in _ring) op.toJson()],
  };

  /// Restores a [CatalogSyncLog] from [snapshot] without changing `epoch`.
  factory CatalogSyncLog.fromSnapshot(
    Map<String, Object?> snapshot, {
    int Function()? nowMs,
  }) {
    final etagsMap = <String, String>{};
    final rawEtags = snapshot['etags'];
    if (rawEtags is Map<String, Object?>) {
      for (final entry in rawEtags.entries) {
        if (entry.value is String) {
          etagsMap[entry.key] = entry.value as String;
        }
      }
    }

    final log = CatalogSyncLog(
      initialEpoch: (snapshot['epoch'] as num).toInt(),
      maxRingSize:
          (snapshot['maxRingSize'] as num?)?.toInt() ?? defaultRingSize,
      etagRegistry: StaticEtagRegistry(initialEtags: etagsMap),
      nowMs: nowMs,
    );
    log._catalogSeq = (snapshot['catalogSeq'] as num).toInt();

    for (final raw in (snapshot['projects'] as List<Object?>?) ?? const []) {
      final item = CatalogProject.fromJson(raw as Map<String, Object?>);
      log._projects[item.id] = item;
    }
    for (final raw in (snapshot['sessions'] as List<Object?>?) ?? const []) {
      final item = CatalogSessionSummary.fromJson(raw as Map<String, Object?>);
      log._sessions[item.id] = item;
    }
    for (final raw in (snapshot['bots'] as List<Object?>?) ?? const []) {
      final item = CatalogBotSummary.fromJson(raw as Map<String, Object?>);
      log._bots[item.id] = item;
    }
    for (final raw in (snapshot['groups'] as List<Object?>?) ?? const []) {
      final item = CatalogGroupSummary.fromJson(raw as Map<String, Object?>);
      log._groups[item.id] = item;
    }
    for (final raw in (snapshot['boards'] as List<Object?>?) ?? const []) {
      final item = CatalogBoardSummary.fromJson(raw as Map<String, Object?>);
      log._boards[item.boardKey] = item;
    }
    final rawWatermarks = snapshot['readWatermarks'];
    if (rawWatermarks is Map<String, Object?>) {
      for (final entry in rawWatermarks.entries) {
        if (entry.value is num) {
          log._readWatermarks[entry.key] = (entry.value as num).toInt();
        }
      }
    }
    if (snapshot['screenCapability'] is Map<String, Object?>) {
      log._screenCapability = CatalogScreenCapability.fromJson(
        snapshot['screenCapability'] as Map<String, Object?>,
      );
    }
    for (final raw in (snapshot['ring'] as List<Object?>?) ?? const []) {
      log._ring.addLast(CatalogOp.fromJson(raw as Map<String, Object?>));
    }
    while (log._ring.length > log.maxRingSize) {
      log._ring.removeFirst();
    }
    return log;
  }
}
