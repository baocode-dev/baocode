import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'swarm_model.dart';

/// Reads the current [SwarmSnapshot] for [swarmId] under [brainDir], or null
/// when no swarm exists for that conversation yet.
///
/// When [activeSince] is given, worker transcripts last modified before
/// [activeSince] are treated as stale (from a prior process) so orphaned
/// workers do not appear stuck as `working`.
SwarmSnapshot? readSwarmSnapshotSync(
  String brainDir,
  String swarmId, {
  DateTime? activeSince,
  Map<String, DateTime> stoppedUntil = const {},
}) {
  final dir = Directory(
    p.join(brainDir, swarmId, '.system_generated', 'swarm'),
  );
  if (!dir.existsSync()) return null;
  final membersFile = File(p.join(dir.path, 'members.json'));
  if (!membersFile.existsSync()) return null;
  final boardFile = File(p.join(dir.path, 'board.jsonl'));
  final planFile = File(p.join(dir.path, 'plan.json'));
  final viewFile = File(p.join(dir.path, 'view.json'));
  try {
    final membersJson = membersFile.readAsStringSync();
    final membersMtime = membersFile.lastModifiedSync();
    final allowUnwrittenWorking =
        activeSince == null || !membersMtime.isBefore(activeSince);
    final boardJsonl = boardFile.existsSync()
        ? boardFile.readAsStringSync()
        : '';
    final planJson = planFile.existsSync() ? planFile.readAsStringSync() : null;
    final viewJson = viewFile.existsSync() ? viewFile.readAsStringSync() : null;

    final transcripts = <String, MemberTranscriptSummary>{};
    final stoppedMembers = <String>{};
    final forkEvidence = <String, SwarmForkCall>{};
    if (jsonDecode(membersJson) case {'members': final Map roster}) {
      for (final MapEntry(key: memberKey, value: entry) in roster.entries) {
        if (entry is! Map) continue;
        final name = '$memberKey';
        final convId = entry['conversation_id'];
        if (convId is! String || convId.isEmpty) continue;
        final tFile = File(
          p.join(
            brainDir,
            convId,
            '.system_generated',
            'logs',
            'transcript.jsonl',
          ),
        );
        final stopCutoff = stoppedUntil[name];
        if (!tFile.existsSync()) {
          if (stopCutoff != null) stoppedMembers.add(name);
          continue;
        }
        try {
          final mtime = tFile.lastModifiedSync();
          if (stopCutoff != null && !mtime.isAfter(stopCutoff)) {
            stoppedMembers.add(name);
          }
          final stale = activeSince != null && mtime.isBefore(activeSince);
          final summary = summarizeWorkerTranscript(
            tFile.readAsStringSync(),
            stale: stale,
          );
          transcripts[convId] = summary;
          for (final call in summary.forkCalls.values) {
            final targetRaw = roster[call.target];
            if (_rosterAddedBy(targetRaw) != name) continue;
            final current = forkEvidence[call.target];
            final attributed = SwarmForkCall(
              caller: name,
              target: call.target,
              fork: call.fork,
              stepIndex: call.stepIndex,
              time: call.time,
            );
            if (current == null || attributed.stepIndex >= current.stepIndex) {
              forkEvidence[call.target] = attributed;
            }
          }
        } on FileSystemException {
          // Being written; retry next poll.
        }
      }
    }
    return buildSwarmSnapshot(
      swarmId: swarmId,
      brainDir: brainDir,
      membersJson: membersJson,
      boardJsonl: boardJsonl,
      planJson: planJson,
      viewJson: viewJson,
      transcripts: transcripts,
      stoppedMembers: stoppedMembers,
      allowUnwrittenWorking: allowUnwrittenWorking,
      forkEvidence: forkEvidence,
    );
  } on Object {
    return null;
  }
}

/// Reads a worker's compact transcript steps from disk for the Members detail
/// inspector.
Future<List<SwarmWorkerStep>> readSwarmWorkerTranscript(
  String brainDir,
  String conversationId,
) async {
  if (brainDir.isEmpty || conversationId.isEmpty) return const [];
  final file = File(
    p.join(
      brainDir,
      conversationId,
      '.system_generated',
      'logs',
      'transcript.jsonl',
    ),
  );
  if (!file.existsSync()) return const [];
  try {
    return parseWorkerTranscriptSteps(await file.readAsString());
  } on Object {
    return const [];
  }
}

class _FileStamp {
  const _FileStamp(this.modifiedMicros, this.size);

  final int modifiedMicros;
  final int size;

  @override
  bool operator ==(Object other) =>
      other is _FileStamp &&
      other.modifiedMicros == modifiedMicros &&
      other.size == size;

  @override
  int get hashCode => Object.hash(modifiedMicros, size);
}

_FileStamp? _stampOf(FileStat stat) =>
    stat.type == FileSystemEntityType.notFound
    ? null
    : _FileStamp(stat.modified.microsecondsSinceEpoch, stat.size);

/// Incrementally reads an append-only UTF-8 JSONL file by byte offset.
///
/// Only complete newline-terminated lines advance [_offset]; any unterminated
/// trailing bytes are exposed as [trailingLine] without advancing [_offset], so
/// both half-written lines and final lines without a trailing `\n` are handled
/// safely without re-reading earlier bytes.
class _IncrementalJsonlReader {
  _FileStamp? _stamp;
  int _offset = 0;
  String? _trailingLine;
  DateTime? _lastMtime;

  String? get trailingLine => _trailingLine;
  DateTime? get lastMtime => _lastMtime;
  bool get exists => _stamp != null;

  void reset() {
    _stamp = null;
    _offset = 0;
    _trailingLine = null;
    _lastMtime = null;
  }

  /// Whether [stat] differs from the last synced file stamp (including file
  /// creation or deletion).
  bool hasChanged(FileStat stat) {
    final nextStamp = _stampOf(stat);
    if (nextStamp == null) {
      return _stamp != null || _offset != 0 || _trailingLine != null;
    }
    return nextStamp != _stamp;
  }

  /// Estimates how many bytes [sync] would read from disk for [stat].
  int pendingBytesFor(FileStat stat, {bool forceReset = false}) {
    final nextStamp = _stampOf(stat);
    if (nextStamp == null) return 0;
    if (forceReset) return stat.size;
    if (nextStamp == _stamp) return 0;
    if (stat.size < _offset ||
        (stat.size == _offset && _trailingLine == null)) {
      return stat.size;
    }
    return stat.size > _offset ? stat.size - _offset : 0;
  }

  /// Checks [file] via `statSync()` and reads only newly appended bytes when
  /// the file changed. Returns `true` if file presence or content changed.
  bool sync(
    File file, {
    required void Function() onReset,
    required void Function(String chunk) onCommittedChunk,
  }) {
    final stat = file.statSync();
    final nextStamp = _stampOf(stat);
    if (nextStamp == null) {
      final hadFile = _stamp != null || _offset != 0 || _trailingLine != null;
      if (hadFile) {
        reset();
        onReset();
      }
      return hadFile;
    }
    if (nextStamp == _stamp) {
      _lastMtime = stat.modified;
      return false;
    }

    // Truncated or overwritten in place with identical byte length.
    if (stat.size < _offset ||
        (stat.size == _offset && _trailingLine == null)) {
      _offset = 0;
      _trailingLine = null;
      onReset();
    }

    if (stat.size > _offset) {
      final raf = file.openSync(mode: FileMode.read);
      try {
        raf.setPositionSync(_offset);
        final bytes = raf.readSync(stat.size - _offset);
        var lastNl = -1;
        for (var i = bytes.length - 1; i >= 0; i--) {
          if (bytes[i] == 0x0A) {
            lastNl = i;
            break;
          }
        }
        if (lastNl >= 0) {
          final committed = utf8.decode(
            bytes.sublist(0, lastNl + 1),
            allowMalformed: true,
          );
          _offset += lastNl + 1;
          onCommittedChunk(committed);
        }
        final tailStart = lastNl + 1;
        if (tailStart < bytes.length) {
          try {
            _trailingLine = utf8.decode(bytes.sublist(tailStart));
          } on FormatException {
            // Incomplete multi-byte UTF-8 sequence at EOF; retry next poll.
            _trailingLine = null;
          }
        } else {
          _trailingLine = null;
        }
      } finally {
        raf.closeSync();
      }
    } else {
      _trailingLine = null;
    }

    _stamp = nextStamp;
    _lastMtime = stat.modified;
    return true;
  }
}

class _CachedWorkerTranscript {
  final _IncrementalJsonlReader reader = _IncrementalJsonlReader();
  final WorkerTranscriptAccumulator accumulator = WorkerTranscriptAccumulator();
  MemberTranscriptSummary? summary;
  bool? lastStale;
}

/// Persistent incremental disk state for one `(brainDir, swarmId)` so
/// reopening a previously viewed swarm conversation only runs `statSync`
/// checks instead of re-reading and re-decoding every JSONL log from byte 0.
class _SwarmDiskState {
  _FileStamp? membersStamp;
  DateTime? membersMtime;
  String title = '';
  Map<String, Object?>? rawRoster;
  Set<String> rosterNames = const {};
  RosterMentionIndex mentionIndex = RosterMentionIndex(const {});

  final _IncrementalJsonlReader boardReader = _IncrementalJsonlReader();
  final SwarmBoardAccumulator board = SwarmBoardAccumulator();

  _FileStamp? planStamp;
  SwarmPlan? plan;

  _FileStamp? viewStamp;
  SwarmOverviewData? overview;

  final Map<String, _CachedWorkerTranscript> workers = {};

  void reset() {
    membersStamp = null;
    membersMtime = null;
    title = '';
    rawRoster = null;
    rosterNames = const {};
    mentionIndex = RosterMentionIndex(const {});
    boardReader.reset();
    board.reset();
    planStamp = null;
    plan = null;
    viewStamp = null;
    overview = null;
    workers.clear();
  }

  /// Syncs all swarm files under [brainDir]/[swarmId] incrementally. Returns
  /// `true` if any on-disk file changed (or disappeared).
  bool syncFromDisk(String brainDir, String swarmId) {
    final swarmDirPath = p.join(
      brainDir,
      swarmId,
      '.system_generated',
      'swarm',
    );
    final membersFile = File(p.join(swarmDirPath, 'members.json'));
    final membersStat = membersFile.statSync();
    final nextMembersStamp = _stampOf(membersStat);
    if (nextMembersStamp == null) {
      if (membersStamp != null) reset();
      return false;
    }

    var anyChanged = false;
    var rosterNamesChanged = false;

    // 1. members.json
    if (nextMembersStamp != membersStamp) {
      try {
        final membersJson = membersFile.readAsStringSync();
        final decoded = jsonDecode(membersJson);
        if (decoded is! Map) return false;
        final parsedMembers = decoded.cast<String, Object?>();
        final nextTitle = '${parsedMembers['title'] ?? ''}'.trim();
        final nextRoster = (parsedMembers['members'] as Map? ?? const {})
            .cast<String, Object?>();
        final nextNames = nextRoster.keys.toSet();
        rosterNamesChanged = !_sameStringSet(rosterNames, nextNames);
        title = nextTitle;
        rawRoster = nextRoster;
        if (rosterNamesChanged) {
          rosterNames = nextNames;
          mentionIndex = RosterMentionIndex(nextNames);
        }
        membersStamp = nextMembersStamp;
        membersMtime = membersStat.modified;
        anyChanged = true;

        final activeConvIds = <String>{};
        for (final entry in nextRoster.values) {
          if (entry is Map) {
            final convId = entry['conversation_id'];
            if (convId is String && convId.isNotEmpty) {
              activeConvIds.add(convId);
            }
          }
        }
        workers.removeWhere((convId, _) => !activeConvIds.contains(convId));
      } on Object {
        // Half-written members.json; retry next poll.
        return false;
      }
    }

    final roster = rawRoster;
    if (roster == null || membersMtime == null) return false;

    // 2. board.jsonl
    final boardFile = File(p.join(swarmDirPath, 'board.jsonl'));
    if (rosterNamesChanged) {
      boardReader.reset();
      board.reset();
    }
    try {
      if (boardReader.sync(
        boardFile,
        onReset: board.reset,
        onCommittedChunk: (chunk) => board.addContent(chunk, mentionIndex),
      )) {
        anyChanged = true;
      }
    } on FileSystemException {
      // Being written; retry next poll.
    }

    // 3. plan.json
    final planFile = File(p.join(swarmDirPath, 'plan.json'));
    final nextPlanStamp = _stampOf(planFile.statSync());
    if (nextPlanStamp != planStamp) {
      if (nextPlanStamp == null) {
        plan = null;
        planStamp = null;
        anyChanged = true;
      } else {
        try {
          final raw = planFile.readAsStringSync();
          if (raw.trim().isEmpty) {
            plan = null;
          } else if (jsonDecode(raw) case final Map pMap) {
            plan = SwarmPlan.fromJson(pMap.cast<String, Object?>());
          }
          planStamp = nextPlanStamp;
          anyChanged = true;
        } on Object {
          // Ignore half-written plan.json; retry next poll.
        }
      }
    }

    // 4. view.json
    final viewFile = File(p.join(swarmDirPath, 'view.json'));
    final nextViewStamp = _stampOf(viewFile.statSync());
    if (nextViewStamp != viewStamp) {
      if (nextViewStamp == null) {
        overview = null;
        viewStamp = null;
        anyChanged = true;
      } else {
        try {
          final raw = viewFile.readAsStringSync();
          if (raw.trim().isEmpty) {
            overview = null;
          } else if (jsonDecode(raw) case final Map vMap) {
            overview = SwarmOverviewData.fromJson(vMap.cast<String, Object?>());
          }
          viewStamp = nextViewStamp;
          anyChanged = true;
        } on Object {
          // Ignore half-written view.json; retry next poll.
        }
      }
    }

    // 5. Worker transcripts
    for (final entry in roster.values) {
      if (entry is! Map) continue;
      final convId = entry['conversation_id'];
      if (convId is! String || convId.isEmpty) continue;
      final tFile = File(
        p.join(
          brainDir,
          convId,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      );
      final cached = workers.putIfAbsent(convId, _CachedWorkerTranscript.new);
      try {
        if (cached.reader.sync(
          tFile,
          onReset: cached.accumulator.reset,
          onCommittedChunk: cached.accumulator.addContent,
        )) {
          // Invalidate cached summary so the watcher rebuilds it with the
          // current activeSince/stoppedUntil state.
          cached.summary = null;
          anyChanged = true;
        }
      } on FileSystemException {
        // Being written; reuse previous summary and retry next poll.
      }
    }

    return anyChanged;
  }

  /// Inspects on-disk file metadata via lightweight `statSync` calls to decide
  /// whether this poll is unchanged, safe for a quick incremental sync on the
  /// current isolate, or heavy enough (a `boardReader.reset()` on roster name
  /// change with an existing board, or unread delta exceeding
  /// [deltaThresholdBytes]) to offload to [Isolate.run].
  _DiskPollPlan planDiskSync(
    String brainDir,
    String swarmId, {
    required int deltaThresholdBytes,
  }) {
    final swarmDirPath = p.join(
      brainDir,
      swarmId,
      '.system_generated',
      'swarm',
    );
    final membersFile = File(p.join(swarmDirPath, 'members.json'));
    final FileStat membersStat;
    try {
      membersStat = membersFile.statSync();
    } on FileSystemException {
      return _DiskPollPlan.unchanged;
    }
    final nextMembersStamp = _stampOf(membersStat);
    if (nextMembersStamp == null) {
      return membersStamp != null
          ? _DiskPollPlan.syncLocal
          : _DiskPollPlan.unchanged;
    }

    var anyChanged = false;
    var roster = rawRoster;
    var rosterNamesChanged = false;
    final hadRoster = membersStamp != null;

    if (nextMembersStamp != membersStamp) {
      anyChanged = true;
      if (membersStat.size > deltaThresholdBytes) {
        return _DiskPollPlan.offloadIsolate;
      }
      try {
        final decoded = jsonDecode(membersFile.readAsStringSync());
        if (decoded is! Map) return _DiskPollPlan.unchanged;
        final nextRoster = (decoded['members'] as Map? ?? const {})
            .cast<String, Object?>();
        final nextNames = nextRoster.keys.toSet();
        rosterNamesChanged = !_sameStringSet(rosterNames, nextNames);
        roster = nextRoster;
      } on Object {
        // Half-written members.json; retry next poll.
        return _DiskPollPlan.unchanged;
      }
    }

    if (roster == null) return _DiskPollPlan.unchanged;

    var unreadBytes = 0;

    // 2. board.jsonl
    final boardFile = File(p.join(swarmDirPath, 'board.jsonl'));
    try {
      final boardStat = boardFile.statSync();
      if (rosterNamesChanged &&
          hadRoster &&
          boardStat.type != FileSystemEntityType.notFound &&
          boardStat.size > 0) {
        return _DiskPollPlan.offloadIsolate;
      }
      if (rosterNamesChanged || boardReader.hasChanged(boardStat)) {
        anyChanged = true;
        unreadBytes += boardReader.pendingBytesFor(
          boardStat,
          forceReset: rosterNamesChanged,
        );
        if (unreadBytes > deltaThresholdBytes) {
          return _DiskPollPlan.offloadIsolate;
        }
      }
    } on FileSystemException {
      // Being written; retry next poll.
    }

    // 3. plan.json
    final planFile = File(p.join(swarmDirPath, 'plan.json'));
    try {
      final planStat = planFile.statSync();
      final nextPlanStamp = _stampOf(planStat);
      if (nextPlanStamp != planStamp) {
        anyChanged = true;
        if (nextPlanStamp != null) {
          unreadBytes += planStat.size;
          if (unreadBytes > deltaThresholdBytes) {
            return _DiskPollPlan.offloadIsolate;
          }
        }
      }
    } on FileSystemException {
      // Retry next poll.
    }

    // 4. view.json
    final viewFile = File(p.join(swarmDirPath, 'view.json'));
    try {
      final viewStat = viewFile.statSync();
      final nextViewStamp = _stampOf(viewStat);
      if (nextViewStamp != viewStamp) {
        anyChanged = true;
        if (nextViewStamp != null) {
          unreadBytes += viewStat.size;
          if (unreadBytes > deltaThresholdBytes) {
            return _DiskPollPlan.offloadIsolate;
          }
        }
      }
    } on FileSystemException {
      // Retry next poll.
    }

    // 5. Worker transcripts
    for (final entry in roster.values) {
      if (entry is! Map) continue;
      final convId = entry['conversation_id'];
      if (convId is! String || convId.isEmpty) continue;
      final tFile = File(
        p.join(
          brainDir,
          convId,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        ),
      );
      try {
        final tStat = tFile.statSync();
        final cached = workers[convId];
        if (cached == null) {
          if (tStat.type != FileSystemEntityType.notFound) {
            anyChanged = true;
            unreadBytes += tStat.size;
            if (unreadBytes > deltaThresholdBytes) {
              return _DiskPollPlan.offloadIsolate;
            }
          }
        } else if (cached.reader.hasChanged(tStat)) {
          anyChanged = true;
          unreadBytes += cached.reader.pendingBytesFor(tStat);
          if (unreadBytes > deltaThresholdBytes) {
            return _DiskPollPlan.offloadIsolate;
          }
        }
      } on FileSystemException {
        // Retry next poll.
      }
    }

    return anyChanged ? _DiskPollPlan.syncLocal : _DiskPollPlan.unchanged;
  }
}

enum _DiskPollPlan { unchanged, syncLocal, offloadIsolate }

/// Top-level helper for [Isolate.run] to cold-load a swarm's JSONL files off
/// the UI isolate without capturing [SwarmWatcher] instance state.
Future<_SwarmDiskState> _loadSwarmDiskStateAsideAsync(
  String brainDir,
  String swarmId,
) => Isolate.run(() => _loadSwarmDiskStateAside(brainDir, swarmId));

_SwarmDiskState _loadSwarmDiskStateAside(String brainDir, String swarmId) {
  final state = _SwarmDiskState();
  state.syncFromDisk(brainDir, swarmId);
  return state;
}

/// Top-level helper for [Isolate.run] to incrementally sync (or re-parse after
/// a roster change / large delta) an existing [_SwarmDiskState] off the UI
/// isolate without capturing [SwarmWatcher] instance state.
Future<({_SwarmDiskState state, bool changed})> _syncSwarmDiskStateAsideAsync(
  String brainDir,
  String swarmId,
  _SwarmDiskState current,
) => Isolate.run(() => _syncSwarmDiskStateAside(brainDir, swarmId, current));

({_SwarmDiskState state, bool changed}) _syncSwarmDiskStateAside(
  String brainDir,
  String swarmId,
  _SwarmDiskState current,
) {
  final changed = current.syncFromDisk(brainDir, swarmId);
  return (state: current, changed: changed);
}

bool _sameStringSet(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

String? _rosterAddedBy(Object? raw) {
  if (raw is! Map) return null;
  return (raw['added_by'] ??
          raw['parent'] ??
          raw['parent_name'] ??
          raw['parentName'])
      as String?;
}

/// One newly observed model-call usage entry from a non-coordinator swarm
/// member's `transcript.jsonl`.
typedef SwarmWorkerUsageEvent = ({
  String memberName,
  String conversationId,
  SwarmMemberRole role,
  String? memberModel,
  String? brief,
  WorkerUsageEntry usage,
});

/// Watches an Antigravity conversation's `.system_generated/swarm/` directory
/// and emits a fresh [SwarmSnapshot] whenever the board, roster, plan, or
/// worker transcripts change.
class SwarmWatcher {
  SwarmWatcher({
    required this.brainDir,
    required this.swarmId,
    required this.onSnapshot,
    this.onWorkerUsage,
    this.activeSince,
    this.recordUsageSince,
    this.pollInterval = const Duration(milliseconds: 1200),
  });

  static const _fsDebounce = Duration(milliseconds: 50);

  /// Unread byte delta threshold above which a single poll offloads reading
  /// and JSONL parsing to [Isolate.run] instead of blocking the UI isolate.
  @visibleForTesting
  static int isolateDeltaThresholdBytes = 256 * 1024;

  /// Bounded process-wide LRU cache of parsed incremental swarm disk states,
  /// keyed by `(brainDir, swarmId)` so switching conversations does not
  /// re-read and re-decode unchanged JSONL logs from byte 0.
  static final Map<String, _SwarmDiskState> _diskCache = {};
  static const _maxCachedSwarms = 16;

  /// Bounded process-wide set of `conversationId:stepIndex` keys already
  /// emitted to [onWorkerUsage], preventing duplicate ledger writes across
  /// conversation switches or watcher restarts within the same process.
  static final Set<String> _emittedUsageKeys = <String>{};
  static const _maxEmittedUsageKeys = 20000;

  /// Cached inherited usage fingerprints, keyed by the real fork source
  /// conversation and creation time, invalidated by the source accumulator's
  /// usage revision. Avoids copying/scanning the full source history per poll.
  static final Map<String, ({int revision, Set<String> fingerprints})>
  _forkInheritedFingerprintCache = {};

  /// How many exact inherited calls this process declined to emit. These are
  /// source-conversation calls, not savings or a claim about total cost.
  static int _suppressedForkUsageCount = 0;

  @visibleForTesting
  static int get suppressedForkUsageCount => _suppressedForkUsageCount;

  /// Clears cached incremental disk states (e.g. between tests).
  @visibleForTesting
  static void clearDiskCache() {
    _diskCache.clear();
    _emittedUsageKeys.clear();
    _forkInheritedFingerprintCache.clear();
    _suppressedForkUsageCount = 0;
  }

  static bool _markUsageEmitted(String key) {
    if (!_emittedUsageKeys.add(key)) return false;
    while (_emittedUsageKeys.length > _maxEmittedUsageKeys) {
      _emittedUsageKeys.remove(_emittedUsageKeys.first);
    }
    return true;
  }

  static String _cacheKey(String brainDir, String swarmId) =>
      '$brainDir\x00$swarmId';

  static _SwarmDiskState _acquireDiskState(String brainDir, String swarmId) {
    final key = _cacheKey(brainDir, swarmId);
    final existing = _diskCache.remove(key);
    final state = existing ?? _SwarmDiskState();
    _diskCache[key] = state;
    while (_diskCache.length > _maxCachedSwarms) {
      _diskCache.remove(_diskCache.keys.first);
    }
    return state;
  }

  static void _storeDiskState(
    String brainDir,
    String swarmId,
    _SwarmDiskState state,
  ) {
    final key = _cacheKey(brainDir, swarmId);
    _diskCache.remove(key);
    _diskCache[key] = state;
    while (_diskCache.length > _maxCachedSwarms) {
      _diskCache.remove(_diskCache.keys.first);
    }
  }

  final String brainDir;
  final String swarmId;
  final void Function(SwarmSnapshot snapshot) onSnapshot;
  final void Function(List<SwarmWorkerUsageEvent> events)? onWorkerUsage;
  DateTime? activeSince;
  final DateTime? recordUsageSince;
  final Duration pollInterval;

  final Map<String, DateTime> _stoppedUntil = {};
  final Map<String, int> _reportedUsageCount = {};
  Timer? _timer;
  Timer? _fsDebounceTimer;
  StreamSubscription<FileSystemEvent>? _fsWatch;
  String? _lastSignature;
  bool _disposed = false;

  // Incremental disk caches so idle polls only run lightweight statSync calls
  // and appended JSONL files only decode newly written bytes.
  int _stateVersion = 0;
  int _lastPolledStateVersion = -1;
  bool _hasBuiltSnapshot = false;
  bool _syncInFlight = false;
  bool _pollQueued = false;
  int _isolateOffloadCount = 0;

  /// Number of times this watcher offloaded disk reading/parsing to
  /// [Isolate.run] (for tests).
  @visibleForTesting
  int get isolateOffloadCount => _isolateOffloadCount;

  /// Whether an offloaded [Isolate.run] sync is currently in flight (for tests).
  @visibleForTesting
  bool get isSyncInFlight => _syncInFlight;

  late _SwarmDiskState _disk = _acquireDiskState(brainDir, swarmId);

  /// Marks [memberName] as stopped so the UI settles immediately and ignores
  /// any trailing flush written while `session/cancel` unwinds; if the member
  /// is later re-woken with writes past the grace window, it resumes working.
  void markStopped(
    String memberName, [
    Duration grace = const Duration(seconds: 2),
  ]) {
    _stoppedUntil[memberName] = DateTime.now().add(grace);
    _lastSignature = null;
    _stateVersion++;
  }

  /// Updates the process start timestamp used to ignore stale transcripts from
  /// prior `agy` processes.
  void updateActiveSince(DateTime time) {
    activeSince = time;
    _lastSignature = null;
    _stateVersion++;
  }

  void start() {
    if (_disposed || _timer != null) return;
    _poll();
    if (_disposed) return;
    _timer = Timer.periodic(pollInterval, (_) => _poll());
  }

  /// Like [start], but when this swarm has not been parsed in this process yet
  /// and exists on disk, parses its initial JSONL logs inside [Isolate.run] so
  /// switching into a large swarm conversation does not stall the UI thread.
  void startAsync() {
    if (_disposed || _timer != null || _syncInFlight) return;
    if (_disk.membersStamp != null) {
      _poll();
      if (!_disposed) {
        _timer ??= Timer.periodic(pollInterval, (_) => _poll());
      }
      return;
    }
    final membersFile = File(
      p.join(brainDir, swarmId, '.system_generated', 'swarm', 'members.json'),
    );
    if (!membersFile.existsSync()) {
      _timer = Timer.periodic(pollInterval, (_) => _poll());
      return;
    }
    _attachDirWatch();
    _syncInFlight = true;
    _isolateOffloadCount++;
    final dir = brainDir;
    final id = swarmId;
    unawaited(
      _loadSwarmDiskStateAsideAsync(dir, id).then(
        (loaded) {
          _syncInFlight = false;
          if (_disposed) return;
          if (_disk.membersStamp == null && loaded.membersStamp != null) {
            _disk = loaded;
            _storeDiskState(dir, id, loaded);
          }
          _pollQueued = false;
          _poll();
          if (!_disposed) {
            _timer ??= Timer.periodic(pollInterval, (_) => _poll());
          }
        },
        onError: (Object _) {
          _syncInFlight = false;
          if (_disposed) return;
          _pollQueued = false;
          _poll();
          if (!_disposed) {
            _timer ??= Timer.periodic(pollInterval, (_) => _poll());
          }
        },
      ),
    );
  }

  void _attachDirWatch() {
    if (_fsWatch != null || _disposed) return;
    final dir = Directory(
      p.join(brainDir, swarmId, '.system_generated', 'swarm'),
    );
    if (!dir.existsSync()) return;
    try {
      _fsWatch = dir.watch().listen(
        (_) => _scheduleFsPoll(),
        onError: (Object _) {},
      );
    } on FileSystemException {
      // Timer polling still runs.
    }
  }

  void _scheduleFsPoll() {
    if (_disposed) return;
    _fsDebounceTimer ??= Timer(_fsDebounce, () {
      _fsDebounceTimer = null;
      _poll();
    });
  }

  /// Triggers an immediate synchronous read (e.g., right after a `swarm` or
  /// `post_message` tool completes).
  void checkNow() {
    _fsDebounceTimer?.cancel();
    _fsDebounceTimer = null;
    _poll();
  }

  void _poll() {
    if (_disposed) return;
    if (_syncInFlight) {
      _pollQueued = true;
      return;
    }
    final plan = _disk.planDiskSync(
      brainDir,
      swarmId,
      deltaThresholdBytes: isolateDeltaThresholdBytes,
    );
    if (plan == _DiskPollPlan.offloadIsolate) {
      _runOffloadedSync();
      return;
    }
    final diskChanged =
        plan == _DiskPollPlan.syncLocal &&
        _disk.syncFromDisk(brainDir, swarmId);
    _emitFromDiskState(diskChanged: diskChanged);
  }

  void _runOffloadedSync() {
    _syncInFlight = true;
    _isolateOffloadCount++;
    final dir = brainDir;
    final id = swarmId;
    final snapshotState = _disk;
    unawaited(
      _syncSwarmDiskStateAsideAsync(dir, id, snapshotState).then(
        (result) {
          _syncInFlight = false;
          if (_disposed) return;
          _disk = result.state;
          _storeDiskState(dir, id, result.state);
          _emitFromDiskState(diskChanged: result.changed);
          if (!_disposed && _pollQueued) {
            _pollQueued = false;
            _poll();
          }
        },
        onError: (Object _) {
          _syncInFlight = false;
          if (_disposed) return;
          if (_pollQueued) {
            _pollQueued = false;
            _poll();
          }
        },
      ),
    );
  }

  void _emitFromDiskState({required bool diskChanged}) {
    if (_disposed) return;
    var anyChanged = diskChanged || _lastPolledStateVersion != _stateVersion;

    final rawRoster = _disk.rawRoster;
    final membersMtime = _disk.membersMtime;
    if (rawRoster == null || membersMtime == null) {
      _hasBuiltSnapshot = false;
      return;
    }
    _attachDirWatch();

    final forkEvidence = <String, SwarmForkCall>{};
    final transcripts = <String, MemberTranscriptSummary>{};
    final stoppedMembers = <String>{};
    for (final MapEntry(key: memberKey, value: entry) in rawRoster.entries) {
      if (entry is! Map) continue;
      final name = memberKey;
      final convId = entry['conversation_id'];
      if (convId is! String || convId.isEmpty) continue;
      final cached = _disk.workers[convId];
      final stopCutoff = _stoppedUntil[name];
      final mtime = cached?.reader.lastMtime;
      if (cached == null || !cached.reader.exists || mtime == null) {
        if (stopCutoff != null) stoppedMembers.add(name);
        if (cached != null && cached.summary != null) {
          cached.summary = null;
          cached.lastStale = null;
          anyChanged = true;
        }
        continue;
      }

      if (stopCutoff != null && !mtime.isAfter(stopCutoff)) {
        stoppedMembers.add(name);
      }
      final stale = activeSince != null && mtime.isBefore(activeSince!);
      if (cached.summary == null || cached.lastStale != stale) {
        cached.summary = cached.accumulator.buildSummary(
          stale: stale,
          trailingLine: cached.reader.trailingLine,
        );
        cached.lastStale = stale;
        anyChanged = true;
      }
      if (cached.summary case final summary?) {
        transcripts[convId] = summary;
        for (final call in summary.forkCalls.values) {
          // The accumulator cannot know the roster name of the transcript it
          // parses. The current loop's member key is the transcript owner;
          // inherited history is rejected by the target's roster `added_by`.
          final targetRaw = rawRoster[call.target];
          if (_rosterAddedBy(targetRaw) != name) continue;
          final current = forkEvidence[call.target];
          final attributed = SwarmForkCall(
            caller: name,
            target: call.target,
            fork: call.fork,
            stepIndex: call.stepIndex,
            time: call.time,
          );
          if (current == null || attributed.stepIndex >= current.stepIndex) {
            forkEvidence[call.target] = attributed;
          }
        }
      }
    }

    // Fast path: nothing on disk and no watcher state changed since last build.
    if (!anyChanged && _hasBuiltSnapshot) return;

    _lastPolledStateVersion = _stateVersion;
    _hasBuiltSnapshot = true;

    final allowUnwrittenWorking =
        activeSince == null || !membersMtime.isBefore(activeSince!);
    final effectiveBoard = _disk.board.cloneWithTrailingLine(
      _disk.boardReader.trailingLine,
      _disk.mentionIndex,
    );
    final snapshot = buildSwarmSnapshotFromParsed(
      swarmId: swarmId,
      title: _disk.title,
      rawRoster: rawRoster,
      board: effectiveBoard,
      brainDir: brainDir,
      plan: _disk.plan,
      overview: _disk.overview,
      transcripts: transcripts,
      stoppedMembers: stoppedMembers,
      allowUnwrittenWorking: allowUnwrittenWorking,
      forkEvidence: forkEvidence,
    );

    // Clear stop overrides once a member has woken up again past its cutoff.
    for (final m in snapshot.members) {
      if (m.status == SwarmMemberStatus.working) {
        _stoppedUntil.remove(m.name);
      }
    }
    // Flush incremental worker usage even when the visual snapshot signature
    // does not change (e.g., cached tokens or resumed watcher state).
    _flushWorkerUsage(rawRoster, effectiveBoard, forkEvidence: forkEvidence);

    final sig = jsonEncode({
      'title': snapshot.title,
      'head': snapshot.headSeq,
      'msgs': snapshot.messages.length,
      'members': [
        for (final m in snapshot.members)
          [
            m.name,
            m.status.name,
            m.model,
            m.appliedModel,
            m.desiredModel,
            m.workspaceMode,
            m.parent,
            m.fork,
            m.mode,
            m.effort,
            m.channels,
            m.waitSince,
            m.lastReadSeq,
            m.lastPostSeq,
            m.lastPostTime,
            m.brief,
            m.stepsCount,
            m.totalTokens,
            m.postsCount,
            m.unreadCount,
            m.currentActivity,
            m.failure,
            m.failureIsQuota,
            m.steps.length,
            m.steps.lastOrNull?.detail?.length,
          ],
      ],
      'channels': [for (final c in snapshot.channels) c.toJson()],
      'edges': [for (final e in snapshot.edges) e.toJson()],
      'plan': snapshot.plan?.toJson(),
      'overview': snapshot.overview?.toJson(),
    });
    if (sig == _lastSignature) return;
    _lastSignature = sig;
    onSnapshot(snapshot);
  }

  void _flushWorkerUsage(
    Map<String, Object?> rawRoster,
    SwarmBoardAccumulator board, {
    required SwarmForkEvidence forkEvidence,
  }) {
    final callback = onWorkerUsage;
    if (callback == null || _disposed) return;
    final cutoff = recordUsageSince?.toUtc();
    final events = <SwarmWorkerUsageEvent>[];

    // Exact fingerprints of calls in the real fork source before the
    // structured `add` line. Provenance must be valid (roster added_by equals
    // the call's transcript owner) and carry a creation time. Source step
    // indexes are never compared: they belong to a different conversation.
    final inheritedByTarget = <String, Set<String>>{};
    for (final call in forkEvidence.values) {
      final created = call.time == null
          ? null
          : DateTime.tryParse(call.time!)?.toUtc();
      if (created == null) continue;
      final targetRaw = rawRoster[call.target];
      if (_rosterAddedBy(targetRaw) != call.caller) continue;
      final sourceRaw = rawRoster[call.fork];
      if (sourceRaw is! Map) continue;
      final sourceConv = sourceRaw['conversation_id'];
      if (sourceConv is! String || sourceConv.isEmpty) continue;
      final source = _disk.workers[sourceConv]?.accumulator;
      if (source == null) continue;

      final cacheKey = '$brainDir\x00$sourceConv\x00${call.time}';
      final cachedFingerprints = _forkInheritedFingerprintCache.remove(
        cacheKey,
      );
      if (cachedFingerprints != null) {
        _forkInheritedFingerprintCache[cacheKey] = cachedFingerprints;
      }
      if (cachedFingerprints == null ||
          cachedFingerprints.revision != source.usageRevision) {
        final fingerprints = <String>{};
        for (final entry in source.usageEntries) {
          final at = DateTime.tryParse(entry.time ?? '')?.toUtc();
          if (at == null || !at.isBefore(created)) continue;
          final fingerprint = entry.fingerprint;
          if (fingerprint != null) fingerprints.add(fingerprint);
        }
        _forkInheritedFingerprintCache[cacheKey] = (
          revision: source.usageRevision,
          fingerprints: fingerprints,
        );
      }
      inheritedByTarget[call.target] =
          _forkInheritedFingerprintCache[cacheKey]!.fingerprints;
      while (_forkInheritedFingerprintCache.length > 64) {
        _forkInheritedFingerprintCache.remove(
          _forkInheritedFingerprintCache.keys.first,
        );
      }
    }

    for (final MapEntry(key: memberKey, value: entry) in rawRoster.entries) {
      if (entry is! Map) continue;
      final convId = entry['conversation_id'];
      if (convId is! String || convId.isEmpty || convId == swarmId) continue;
      final role = SwarmMemberRole.parse(entry['role'] as String?, memberKey);
      if (role == SwarmMemberRole.coordinator) continue;
      final cached = _disk.workers[convId];
      if (cached == null || !cached.reader.exists) continue;

      final committed = cached.accumulator.usageEntries;
      var start = _reportedUsageCount[convId] ?? 0;
      if (start > committed.length) start = 0;

      final pending = <WorkerUsageEntry>[
        for (var i = start; i < committed.length; i++) committed[i],
      ];
      _reportedUsageCount[convId] = committed.length;

      final trailing = cached.reader.trailingLine;
      if (trailing != null && trailing.trim().isNotEmpty) {
        final probe = WorkerTranscriptAccumulator()..addLine(trailing);
        if (probe.usageEntries.isNotEmpty) {
          pending.addAll(probe.usageEntries);
        }
      }
      if (pending.isEmpty) continue;

      // Roster `model` often echoes the desired/forked model. Only a native
      // applied/current field is a safe fallback when a call omits its own
      // model; downstream attribution still prefers per-call `usage.model`.
      final memberModel =
          (entry['applied_model'] ??
                  entry['appliedModel'] ??
                  entry['current_model'] ??
                  entry['model'])
              as String?;
      final brief = board.briefs[memberKey];
      final mtimeUtc = cached.reader.lastMtime?.toUtc();

      final inherited = inheritedByTarget[memberKey];
      for (final usage in pending) {
        if (inherited != null &&
            usage.fingerprint != null &&
            inherited.contains(usage.fingerprint!)) {
          _suppressedForkUsageCount++;
          continue;
        }
        if (cutoff != null) {
          final parsedAt = usage.time != null
              ? DateTime.tryParse(usage.time!)?.toUtc()
              : null;
          if (parsedAt != null) {
            if (parsedAt.isBefore(cutoff)) continue;
          } else if (mtimeUtc != null && mtimeUtc.isBefore(cutoff)) {
            continue;
          }
        }
        if (!_markUsageEmitted('$convId:${usage.stepIndex}')) continue;
        events.add((
          memberName: memberKey,
          conversationId: convId,
          role: role,
          memberModel: memberModel,
          brief: brief,
          usage: usage,
        ));
      }
    }

    if (events.isNotEmpty) {
      callback(events);
    }
  }

  void dispose() {
    _disposed = true;
    _pollQueued = false;
    _timer?.cancel();
    _timer = null;
    _fsDebounceTimer?.cancel();
    _fsDebounceTimer = null;
    unawaited(_fsWatch?.cancel());
    _fsWatch = null;
    _hasBuiltSnapshot = false;
  }
}
