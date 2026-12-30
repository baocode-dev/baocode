import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show debugPrint, immutable, listEquals, visibleForTesting;

import '../remote/remote_location.dart' show RemoteLocation;
import 'orchestrator_board_stub.dart'
    if (dart.library.io) 'orchestrator_board_io.dart'
    as storage_impl;

/// Marker embedded in the `<system-reminder>` of internal orchestrator worker
/// and handover sessions so session catalogs exclude them from the sidebar.
const String orchestratorInternalSessionMarker =
    '<baocode-orchestrator-internal/>';

/// Canonical display name of the main coordinator on the shared board.
const String orchestratorCoordinatorName = '指挥官';

/// Unified mode selector id representing Orchestrator Mode alongside
/// kernel-provided modes (`agent`, `ask`, `plan`).
///
/// Kept strictly per-session (never written to global new-chat defaults) so
/// newly created, worker, sub-session, and bot conversations never inherit
/// Orchestrator Mode implicitly.
const String orchestratorModeId = '__orchestrator__';

/// Reserved sender name used for framework-generated board notices (such as
/// automatic worker turn-error wakeups).
const String orchestratorSystemName = 'system';

/// Whether [raw] matches the reserved framework sender name case-insensitively.
bool isOrchestratorSystemName(String raw) =>
    raw.trim().toLowerCase() == orchestratorSystemName;

/// Normalizes an agent/kernel display label to its canonical kernel/plugin id.
String canonicalOrchestratorAgentId(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty) return 'claude-code';
  if (value == 'claude-code' ||
      value == 'claude code' ||
      value == 'claude' ||
      value == 'claude_code' ||
      value == 'claudecode') {
    return 'claude-code';
  }
  if (value == 'codex' || value.contains('codex')) return 'codex';
  if (value == 'antigravity' || value == 'agy' || value.contains('gemini')) {
    return 'antigravity';
  }
  return value.replaceAll(RegExp(r'\s+'), '-');
}

/// Default display label for a canonical agent/kernel id.
String defaultOrchestratorAgentLabel(String agentId) {
  return switch (canonicalOrchestratorAgentId(agentId)) {
    'claude-code' => 'Claude Code',
    'codex' => 'Codex',
    'antigravity' => 'Antigravity',
    final other => other,
  };
}

/// Compact display label for an effort / thinking strength id.
String formatOrchestratorEffortLabel(String raw) {
  final value = raw.trim().toLowerCase();
  return switch (value) {
    '' => '',
    'none' || 'off' => 'Off',
    'minimal' => 'Minimal',
    'low' => 'Low',
    'medium' || 'med' => 'Medium',
    'high' => 'High',
    'xhigh' || 'very_high' || 'very-high' => 'XHigh',
    'max' => 'Max',
    _ => raw.trim(),
  };
}

/// Strips redundant provider and plugin routing prefixes (e.g.
/// `@provider/deepseek-v4.1-flash` -> `deepseek-v4.1-flash`,
/// `@plugin:codex/gpt-5.4-codex` -> `gpt-5.4-codex`) and returns `''` for
/// empty values or `inherit`.
String formatOrchestratorShortModel(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'inherit') return '';
  return trimmed
      .replaceFirst(RegExp(r'^@plugin:[^/]+/'), '')
      .replaceFirst(RegExp(r'^@[^/]+/'), '');
}

/// Formats model version + optional thinking effort as a compact single label
/// (e.g. `gpt-5.4-codex · High` or `claude-opus-4-6`), returning `''` when
/// neither is known.
String formatOrchestratorModelAndEffort(String rawModel, String rawEffort) {
  final model = formatOrchestratorShortModel(rawModel);
  final effort = rawEffort.trim().isEmpty
      ? ''
      : formatOrchestratorEffortLabel(rawEffort);
  if (model.isEmpty) return effort;
  if (effort.isEmpty) return model;
  return '$model · $effort';
}

final _windowsDriveAbsPattern = RegExp(r'^[A-Za-z]:/');

/// Whether [raw] is a POSIX (`/`) or Windows drive (`C:/`) absolute path.
bool isAbsoluteScopePath(String raw) {
  final s = raw.trim().replaceAll('\\', '/');
  return s.startsWith('/') || _windowsDriveAbsPattern.hasMatch(s);
}

/// Folds `.`, `..`, and duplicate `/` segments lexically while preserving
/// glob characters (`*`, `?`) and Windows drive prefixes.
String _foldScopeSegments(String raw) {
  var s = raw.trim().replaceAll('\\', '/');
  if (s.isEmpty) return '';
  var prefix = '';
  if (_windowsDriveAbsPattern.hasMatch(s)) {
    prefix = s.substring(0, 3);
    s = s.substring(3);
  } else if (s.startsWith('/')) {
    prefix = '/';
    s = s.substring(1);
  }
  final stack = <String>[];
  for (final part in s.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (stack.isNotEmpty && stack.last != '..') {
        stack.removeLast();
      } else if (prefix.isEmpty) {
        stack.add('..');
      }
      continue;
    }
    stack.add(part);
  }
  final body = stack.join('/');
  if (prefix.isNotEmpty) {
    return body.isEmpty ? prefix : '$prefix$body';
  }
  return body.isEmpty ? '.' : body;
}

String _stripTrailingScopeSlash(String path) {
  var s = path;
  while (s.endsWith('/') &&
      s.length > 1 &&
      !RegExp(r'^[A-Za-z]:/$').hasMatch(s)) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Resolves a worker's effective location `cwd` from optional [worktreePath],
/// [projectPath], and [fallbackCwd].
///
/// Prefers [worktreePath], then [projectPath], then [fallbackCwd]. When
/// [worktreePath] is a bare path on a remote host (e.g. `/remote/repo-wt`
/// under `ssh://user@host/remote/repo`), qualifies it with that remote host
/// prefix so `KernelContext.cwd` and `SessionRecord.cwd` route to the remote
/// host instead of falling back to the local machine.
String? resolveOrchestratorLocationCwd({
  String? worktreePath,
  String? projectPath,
  String? fallbackCwd,
}) {
  final trimmedProject = projectPath?.trim();
  final effectiveProject = (trimmedProject != null && trimmedProject.isNotEmpty)
      ? trimmedProject
      : null;
  final trimmedFallback = fallbackCwd?.trim();
  final effectiveFallback =
      (trimmedFallback != null && trimmedFallback.isNotEmpty)
      ? trimmedFallback
      : null;
  final trimmedWorktree = worktreePath?.trim();
  if (trimmedWorktree != null && trimmedWorktree.isNotEmpty) {
    if (RemoteLocation.isRemote(trimmedWorktree)) {
      return trimmedWorktree;
    }
    final hostSource = effectiveProject ?? effectiveFallback ?? '';
    final remoteHost = RemoteLocation.hostOf(hostSource);
    if (remoteHost != null && remoteHost.isNotEmpty) {
      return RemoteLocation.of(remoteHost, trimmedWorktree);
    }
    return trimmedWorktree;
  }
  return effectiveProject ?? effectiveFallback;
}

/// Resolves the effective location `cwd` for an orchestrator [member].
String? resolveOrchestratorMemberCwd(
  OrchestratorMemberView member, {
  String? fallbackCwd,
}) => resolveOrchestratorLocationCwd(
  worktreePath: member.worktreePath,
  projectPath: member.projectPath,
  fallbackCwd: fallbackCwd,
);

/// Canonicalizes a repository or worktree root directory (folding `.`/`..`/`//`
/// and resolving symlinks such as `/tmp` -> `/private/tmp`). Preserves remote
/// location prefixes (`ssh://`, `peer://`) without probing the local filesystem.
String canonicalizeScopeRoot(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (RemoteLocation.isRemote(trimmed)) {
    final host = RemoteLocation.hostOf(trimmed);
    if (host != null && host.isNotEmpty) {
      final remotePath = _foldScopeSegments(RemoteLocation.pathOf(trimmed));
      final normalized = RemoteLocation.of(host, remotePath);
      final rootMinLen = RemoteLocation.of(host, '/').length;
      var s = normalized;
      while (s.endsWith('/') && s.length > rootMinLen) {
        s = s.substring(0, s.length - 1);
      }
      return s;
    }
  }
  final folded = _foldScopeSegments(trimmed);
  if (folded.isEmpty) return '';
  var resolved = storage_impl.resolveRealPathSync(folded).replaceAll('\\', '/');
  resolved = _foldScopeSegments(resolved);
  return _stripTrailingScopeSlash(resolved);
}

/// Normalizes a repo-relative path, directory, or glob scope for `files_owned`
/// comparisons, folding `.`, `..`, and duplicate slashes.
String normalizeOrchestratorScopePath(String raw) {
  final folded = _foldScopeSegments(raw);
  if (folded.isEmpty) return '';
  var s = folded;
  while (s.endsWith('/') &&
      s.length > 1 &&
      !RegExp(r'^[A-Za-z]:/$').hasMatch(s)) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

String _resolveWithGlobPrefix(String foldedPath) {
  final starIdx = foldedPath.indexOf('*');
  final qIdx = foldedPath.indexOf('?');
  final firstWild = switch ((starIdx, qIdx)) {
    (-1, -1) => -1,
    (-1, final q) => q,
    (final s, -1) => s,
    (final s, final q) => math.min(s, q),
  };
  if (firstWild < 0) {
    return _foldScopeSegments(storage_impl.resolveRealPathSync(foldedPath));
  }
  final slashBefore = foldedPath.lastIndexOf('/', firstWild);
  if (slashBefore < 0) {
    return foldedPath;
  }
  final staticPrefix = slashBefore == 0
      ? '/'
      : foldedPath.substring(0, slashBefore);
  final suffix = foldedPath.substring(slashBefore + 1);
  final resolvedPrefix = _foldScopeSegments(
    storage_impl.resolveRealPathSync(staticPrefix),
  );
  if (resolvedPrefix.isEmpty) return foldedPath;
  final sep = resolvedPrefix.endsWith('/') ? '' : '/';
  return _foldScopeSegments('$resolvedPrefix$sep$suffix');
}

/// Resolves [rawFilePath] (relative to [cwd] when not absolute) against
/// [rootPath], folding `.`/`..`/`//` and resolving symlinks (including static
/// directory prefixes of glob patterns).
///
/// Returns:
/// - `'.'` when the canonical target equals [rootPath]
/// - a normalized repo-relative path when inside [rootPath]
/// - `null` when outside [rootPath] or when [rawFilePath] is relative with an
///   empty [cwd] (preventing cross-root false matches).
String? resolveScopePathAgainstRoot(
  String rawFilePath, {
  required String rootPath,
  String? cwd,
}) {
  final rawTrimmed = rawFilePath.trim();
  if (rawTrimmed.isEmpty) return null;
  final rawRoot = rootPath.trim();
  if (rawRoot.isEmpty) return null;
  final rawCwd = cwd?.trim() ?? '';

  final rootHost = RemoteLocation.hostOf(rawRoot);
  final fileHost = RemoteLocation.isRemote(rawTrimmed)
      ? RemoteLocation.hostOf(rawTrimmed)
      : (rawCwd.isNotEmpty ? RemoteLocation.hostOf(rawCwd) : null);
  if (rootHost != fileHost) return null;

  if (rootHost != null) {
    final remoteRoot = _stripTrailingScopeSlash(
      _foldScopeSegments(RemoteLocation.pathOf(rawRoot)),
    );
    if (remoteRoot.isEmpty) return null;
    final remoteFile = RemoteLocation.isRemote(rawTrimmed)
        ? RemoteLocation.pathOf(rawTrimmed)
        : rawTrimmed.replaceAll('\\', '/');
    final String candidate;
    if (isAbsoluteScopePath(remoteFile)) {
      candidate = remoteFile;
    } else {
      if (rawCwd.isEmpty) return null;
      final remoteCwd = RemoteLocation.pathOf(rawCwd);
      candidate = '$remoteCwd/$remoteFile';
    }
    final cleanCandidate = _stripTrailingScopeSlash(
      _foldScopeSegments(candidate),
    );
    if (cleanCandidate.isEmpty) return null;
    if (cleanCandidate == remoteRoot) return '.';
    final rootPrefix = remoteRoot.endsWith('/') ? remoteRoot : '$remoteRoot/';
    if (cleanCandidate.startsWith(rootPrefix)) {
      return normalizeOrchestratorScopePath(
        cleanCandidate.substring(rootPrefix.length),
      );
    }
    return null;
  }

  final trimmed = rawTrimmed.replaceAll('\\', '/');
  final canonRoot = canonicalizeScopeRoot(rawRoot);
  if (canonRoot.isEmpty) return null;

  final String candidate;
  if (isAbsoluteScopePath(trimmed)) {
    candidate = trimmed;
  } else {
    final cleanCwd = rawCwd.replaceAll('\\', '/');
    if (cleanCwd.isEmpty) return null;
    candidate = '$cleanCwd/$trimmed';
  }
  final foldedCandidate = _foldScopeSegments(candidate);
  if (foldedCandidate.isEmpty) return null;

  final resolvedCandidate = _resolveWithGlobPrefix(foldedCandidate);
  final cleanCandidate = _stripTrailingScopeSlash(resolvedCandidate);

  if (cleanCandidate == canonRoot) return '.';
  if (cleanCandidate.startsWith('$canonRoot/')) {
    return normalizeOrchestratorScopePath(
      cleanCandidate.substring(canonRoot.length + 1),
    );
  }
  return null;
}

/// Checks whether editing [filePath] (relative to [editCwd] when not absolute)
/// overlaps an exclusive [owned] path/glob registered under [ownedRoot].
///
/// Handles both repo-relative and out-of-root absolute [owned] entries,
/// folding `.`/`..`/`//` and resolving symlinks (including static prefixes of
/// glob patterns and dangling symlink ancestors).
bool scopeEditOverlapsOwned(
  String filePath,
  String owned, {
  required String ownedRoot,
  String? editCwd,
}) {
  final trimmedFile = filePath.trim();
  final trimmedOwned = owned.trim();
  if (trimmedFile.isEmpty || trimmedOwned.isEmpty) return false;

  final normRoot = ownedRoot.trim();
  final normEditCwd = editCwd?.trim() ?? '';
  final ownedHost = RemoteLocation.isRemote(trimmedOwned)
      ? RemoteLocation.hostOf(trimmedOwned)
      : (normRoot.isNotEmpty ? RemoteLocation.hostOf(normRoot) : null);
  final editHost = RemoteLocation.isRemote(trimmedFile)
      ? RemoteLocation.hostOf(trimmedFile)
      : (normEditCwd.isNotEmpty ? RemoteLocation.hostOf(normEditCwd) : null);
  if (ownedHost != editHost) return false;

  if (isAbsoluteScopePath(trimmedOwned) ||
      RemoteLocation.isRemote(trimmedOwned)) {
    if (ownedHost != null) {
      final cleanOwned = _foldScopeSegments(
        RemoteLocation.isRemote(trimmedOwned)
            ? RemoteLocation.pathOf(trimmedOwned)
            : trimmedOwned,
      );
      final remoteFile = RemoteLocation.isRemote(trimmedFile)
          ? RemoteLocation.pathOf(trimmedFile)
          : trimmedFile;
      final String absEdit;
      if (isAbsoluteScopePath(remoteFile)) {
        absEdit = _foldScopeSegments(remoteFile);
      } else {
        if (normEditCwd.isEmpty) return false;
        absEdit = _foldScopeSegments(
          '${RemoteLocation.pathOf(normEditCwd)}/$remoteFile',
        );
      }
      if (absEdit.isEmpty || cleanOwned.isEmpty) return false;
      return orchestratorPathsOverlap(absEdit, cleanOwned);
    }

    final cleanOwned = _resolveWithGlobPrefix(_foldScopeSegments(trimmedOwned));
    final String absEdit;
    if (isAbsoluteScopePath(trimmedFile)) {
      absEdit = _resolveWithGlobPrefix(_foldScopeSegments(trimmedFile));
    } else {
      if (normEditCwd.isEmpty) return false;
      absEdit = _resolveWithGlobPrefix(
        _foldScopeSegments('$normEditCwd/$trimmedFile'),
      );
    }
    if (absEdit.isEmpty || cleanOwned.isEmpty) return false;
    return orchestratorPathsOverlap(absEdit, cleanOwned);
  }

  final relFile = normRoot.isNotEmpty
      ? resolveScopePathAgainstRoot(
          trimmedFile,
          rootPath: normRoot,
          cwd: editCwd,
        )
      : normalizeOrchestratorScopePath(trimmedFile);
  if (relFile == null || relFile.isEmpty) return false;

  final normOwned = normRoot.isNotEmpty
      ? (resolveScopePathAgainstRoot(
              trimmedOwned,
              rootPath: normRoot,
              cwd: normRoot,
            ) ??
            normalizeOrchestratorScopePath(trimmedOwned))
      : normalizeOrchestratorScopePath(trimmedOwned);
  if (normOwned.isEmpty) return false;
  return orchestratorPathsOverlap(relFile, normOwned);
}

/// Checks whether two normalized repo-relative paths, directories, or glob
/// patterns overlap.
bool orchestratorPathsOverlap(String rawA, String rawB) {
  final a = normalizeOrchestratorScopePath(rawA);
  final b = normalizeOrchestratorScopePath(rawB);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final aHasGlob = a.contains('*') || a.contains('?');
  final bHasGlob = b.contains('*') || b.contains('?');
  final aPrefix = _globBase(a);
  final bPrefix = _globBase(b);
  if (aPrefix == '.' || bPrefix == '.') return true;
  if (aHasGlob && !bHasGlob) {
    return _globMatches(a, b) || aPrefix == b || aPrefix.startsWith('$b/');
  }
  if (bHasGlob && !aHasGlob) {
    return _globMatches(b, a) || bPrefix == a || bPrefix.startsWith('$a/');
  }
  return aPrefix == bPrefix ||
      aPrefix.startsWith('$bPrefix/') ||
      bPrefix.startsWith('$aPrefix/');
}

/// Converts [rawPath] to a normalized repo-relative scope path against the
/// first matching directory in [roots] (folding `.`/`..`/`//` and resolving
/// symlinks).
String relativizeOrchestratorScopePath(
  String rawPath, {
  required List<String> roots,
}) {
  final trimmed = rawPath.trim().replaceAll('\\', '/');
  if (trimmed.isEmpty) return '';
  if (isAbsoluteScopePath(trimmed)) {
    for (final root in roots) {
      if (root.trim().isEmpty) continue;
      final rel = resolveScopePathAgainstRoot(trimmed, rootPath: root);
      if (rel != null) return rel;
    }
    return normalizeOrchestratorScopePath(
      storage_impl.resolveRealPathSync(_foldScopeSegments(trimmed)),
    );
  }
  return normalizeOrchestratorScopePath(trimmed);
}

/// Shared pattern matching rate-limit / quota / capacity error notices emitted
/// by Claude Code, Codex, Antigravity, or custom providers.
final RegExp orchestratorRateLimitPattern = RegExp(
  r'(?:(?:http|status|code|error)[:\s]+429\b|\b429\s+(?:too\s+many|rate|quota|limit|error)|^\s*429\b|'
  r'rate[\s_-]?limit|'
  r'quota\s+(?:exceeded|reached|limit|exhausted|error)|'
  r'exceeded\s+(?:your\s+)?quota|(?:out\s+of|no)\s+quota|quota_exceeded|'
  r'usage\s+limit|'
  r'hit\s+your\s+[\w\s-]{0,30}limit|'
  r'(?:session|weekly|5-hour|five[- ]hour|daily|monthly|hourly)\s+limit|'
  r'limit\s+(?:reached|exceeded)|'
  r'too\s+many\s+requests|overloaded|'
  r'(?:at|over|out\s+of)\s+capacity|capacity\s+(?:limit|exceeded|reached|error)|'
  r'no\s+capacity|server\s+capacity|insufficient_quota|限流)',
  caseSensitive: false,
);

bool _globMatches(String pattern, String candidate) {
  final buf = StringBuffer('^');
  for (var i = 0; i < pattern.length; i++) {
    final ch = pattern[i];
    if (ch == '*') {
      if (i + 1 < pattern.length && pattern[i + 1] == '*') {
        buf.write('.*');
        i++;
      } else {
        buf.write('[^/]*');
      }
    } else if (ch == '?') {
      buf.write('[^/]');
    } else {
      buf.write(RegExp.escape(ch));
    }
  }
  buf.write(r'$');
  return RegExp(buf.toString()).hasMatch(candidate);
}

String _globBase(String path) {
  final star = path.indexOf('*');
  if (star < 0) return path;
  final prefix = path.substring(0, star);
  final cleaned = prefix.endsWith('/')
      ? prefix.substring(0, prefix.length - 1)
      : prefix;
  return cleaned.isEmpty ? '.' : cleaned;
}

/// Event kinds recorded in the append-only `<key>.board.jsonl` log.
enum OrchestratorEventType {
  title,
  spawn,
  post,
  model,
  pause,
  resume,
  merge,
  kill,
  close;

  static OrchestratorEventType? parse(Object? raw) {
    if (raw is! String) return null;
    final key = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.name == key) return value;
    }
    return null;
  }
}

/// Live execution state of an orchestrator member, derived purely from its
/// live thread probe and terminal `kill` event (never persisted as mutable
/// status).
enum OrchestratorLiveStatus {
  working,
  waiting,
  stopped,
  killed;

  bool get isAlive => this != killed;
}

/// One immutable event persisted as a single JSON line in `<key>.board.jsonl`.
@immutable
class OrchestratorEvent {
  OrchestratorEvent({
    required this.seq,
    required DateTime ts,
    required this.type,
    this.title,
    this.name,
    this.sessionId,
    this.agent,
    this.model,
    this.effort,
    this.worktreeBranch,
    this.worktreePath,
    this.projectPath,
    List<String> filesOwned = const [],
    this.brief,
    this.from,
    this.text,
    List<String> mentions = const [],
    this.isAll = false,
    this.isDone = false,
    List<String>? broadcastTargets,
    this.adopted = false,
    this.reason,
    this.summary,
  }) : ts = ts.toUtc(),
       filesOwned = List.unmodifiable(filesOwned),
       mentions = List.unmodifiable(mentions),
       broadcastTargets = broadcastTargets == null
           ? null
           : List.unmodifiable(broadcastTargets);

  final int seq;
  final DateTime ts;
  final OrchestratorEventType type;
  final String? title;
  final String? name;
  final String? sessionId;
  final String? agent;
  final String? model;
  final String? effort;
  final String? worktreeBranch;
  final String? worktreePath;
  final String? projectPath;
  final List<String> filesOwned;
  final String? brief;
  final String? from;
  final String? text;
  final List<String> mentions;
  final bool isAll;
  final bool isDone;

  /// Persisted member names targeted by an `isAll` broadcast at post time.
  ///
  /// `null` indicates a non-broadcast event or a legacy log entry predating
  /// deterministic broadcast targeting (which must never reopen `taskDone` on
  /// replay). An empty list `[]` explicitly records a suppressed/rejected
  /// broadcast that woke zero workers.
  final List<String>? broadcastTargets;
  final bool adopted;
  final String? reason;
  final String? summary;

  Map<String, Object?> toJson() => {
    'seq': seq,
    'ts': ts.toUtc().toIso8601String(),
    'type': type.name,
    if (title != null) 'title': title,
    if (name != null) 'name': name,
    if (sessionId != null) 'sessionId': sessionId,
    if (agent != null) 'agent': agent,
    if (model != null) 'model': model,
    if (effort != null) 'effort': effort,
    if (worktreeBranch != null) 'worktreeBranch': worktreeBranch,
    if (worktreePath != null) 'worktreePath': worktreePath,
    if (projectPath != null) 'projectPath': projectPath,
    if (filesOwned.isNotEmpty) 'filesOwned': filesOwned,
    if (brief != null) 'brief': brief,
    if (from != null) 'from': from,
    if (text != null) 'text': text,
    if (mentions.isNotEmpty) 'mentions': mentions,
    if (isAll) 'isAll': true,
    if (isDone) 'isDone': true,
    if (broadcastTargets != null) 'broadcastTargets': broadcastTargets,
    if (adopted) 'adopted': true,
    if (reason != null) 'reason': reason,
    if (summary != null) 'summary': summary,
  };

  String toJsonLine() => jsonEncode(toJson());

  factory OrchestratorEvent.fromJson(Map<Object?, Object?> json) {
    final type = OrchestratorEventType.parse(json['type']);
    if (type == null) {
      throw FormatException('Unknown OrchestratorEventType: ${json['type']}');
    }
    final seq = (json['seq'] as num?)?.toInt() ?? 0;
    final rawTs = json['ts'];
    final ts = rawTs is String
        ? (DateTime.tryParse(rawTs)?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
        : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

    List<String> stringList(Object? raw) => [
      if (raw is List)
        for (final item in raw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];

    List<String>? optStringList(Object? raw) =>
        raw is List ? stringList(raw) : null;

    String? optStr(Object? raw) => raw is String ? raw : null;

    return OrchestratorEvent(
      seq: seq,
      ts: ts,
      type: type,
      title: optStr(json['title']),
      name: optStr(json['name']),
      sessionId: optStr(json['sessionId']),
      agent: optStr(json['agent']),
      model: optStr(json['model']),
      effort: optStr(json['effort']),
      worktreeBranch: optStr(json['worktreeBranch']),
      worktreePath: optStr(json['worktreePath']),
      projectPath: optStr(json['projectPath']),
      filesOwned: stringList(json['filesOwned']),
      brief: optStr(json['brief']),
      from: optStr(json['from']),
      text: optStr(json['text']),
      mentions: stringList(json['mentions']),
      isAll: json['isAll'] == true,
      isDone: json['isDone'] == true,
      broadcastTargets: optStringList(json['broadcastTargets']),
      adopted: json['adopted'] == true,
      reason: optStr(json['reason']),
      summary: optStr(json['summary']),
    );
  }

  /// Parses one JSONL line into an [OrchestratorEvent], returning `null` if
  /// the line is empty or malformed.
  static OrchestratorEvent? tryParseJsonLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      return OrchestratorEvent.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is OrchestratorEvent &&
      other.seq == seq &&
      other.ts == ts &&
      other.type == type &&
      other.title == title &&
      other.name == name &&
      other.sessionId == sessionId &&
      other.agent == agent &&
      other.model == model &&
      other.effort == effort &&
      other.worktreeBranch == worktreeBranch &&
      other.worktreePath == worktreePath &&
      other.projectPath == projectPath &&
      listEquals(other.filesOwned, filesOwned) &&
      other.brief == brief &&
      other.from == from &&
      other.text == text &&
      listEquals(other.mentions, mentions) &&
      other.isAll == isAll &&
      other.isDone == isDone &&
      listEquals(other.broadcastTargets, broadcastTargets) &&
      other.adopted == adopted &&
      other.reason == reason &&
      other.summary == summary;

  @override
  int get hashCode => Object.hashAll([
    seq,
    ts,
    type,
    title,
    name,
    sessionId,
    agent,
    model,
    effort,
    worktreeBranch,
    worktreePath,
    projectPath,
    Object.hashAll(filesOwned),
    brief,
    from,
    text,
    Object.hashAll(mentions),
    isAll,
    isDone,
    broadcastTargets == null ? null : Object.hashAll(broadcastTargets!),
    adopted,
    reason,
    summary,
  ]);
}

/// Projected message row shown in the UI board feed and `board_read`.
@immutable
class OrchestratorBoardMessage {
  OrchestratorBoardMessage({
    required this.seq,
    required DateTime ts,
    required this.from,
    required this.text,
    List<String> mentions = const [],
    this.isAll = false,
    this.isDone = false,
    this.isBrief = false,
    this.isClose = false,
    List<String>? broadcastTargets,
  }) : ts = ts.toUtc(),
       mentions = List.unmodifiable(mentions),
       broadcastTargets = broadcastTargets == null
           ? null
           : List.unmodifiable(broadcastTargets);

  final int seq;
  final DateTime ts;
  final String from;
  final String text;
  final List<String> mentions;
  final bool isAll;
  final bool isDone;
  final bool isBrief;
  final bool isClose;
  final List<String>? broadcastTargets;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorBoardMessage &&
      other.seq == seq &&
      other.ts == ts &&
      other.from == from &&
      other.text == text &&
      listEquals(other.mentions, mentions) &&
      other.isAll == isAll &&
      other.isDone == isDone &&
      other.isBrief == isBrief &&
      other.isClose == isClose &&
      listEquals(other.broadcastTargets, broadcastTargets);

  @override
  int get hashCode => Object.hash(
    seq,
    ts,
    from,
    text,
    Object.hashAll(mentions),
    isAll,
    isDone,
    isBrief,
    isClose,
    broadcastTargets == null ? null : Object.hashAll(broadcastTargets!),
  );
}

/// Live, non-persisted probe sampled directly from a worker's active
/// `AgentThread` / `ChatSession`.
@immutable
class OrchestratorLiveProbe {
  const OrchestratorLiveProbe({
    this.isOpen = false,
    this.isStreaming = false,
    this.waitingOnUser = false,
    this.stepsCount = 0,
    this.currentActivity = '',
    this.failure,
    this.failureIsQuota = false,
  });

  static const empty = OrchestratorLiveProbe();

  final bool isOpen;
  final bool isStreaming;
  final bool waitingOnUser;
  final int stepsCount;
  final String currentActivity;
  final String? failure;
  final bool failureIsQuota;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorLiveProbe &&
      other.isOpen == isOpen &&
      other.isStreaming == isStreaming &&
      other.waitingOnUser == waitingOnUser &&
      other.stepsCount == stepsCount &&
      other.currentActivity == currentActivity &&
      other.failure == failure &&
      other.failureIsQuota == failureIsQuota;

  @override
  int get hashCode => Object.hash(
    isOpen,
    isStreaming,
    waitingOnUser,
    stepsCount,
    currentActivity,
    failure,
    failureIsQuota,
  );
}

/// Purely derived view of one worker member computed by [foldOrchestratorBoard].
@immutable
class OrchestratorMemberView {
  OrchestratorMemberView({
    required this.name,
    this.sessionId,
    required this.agent,
    required this.agentLabel,
    this.model = '',
    this.effort = '',
    this.worktreeBranch,
    this.worktreePath,
    this.projectPath,
    List<String> filesOwned = const [],
    this.brief = '',
    required this.status,
    this.paused = false,
    this.taskDone = false,
    this.merged = false,
    this.adopted = false,
    this.waitingOnUser = false,
    this.postsCount = 0,
    this.lastPostSeq = 0,
    this.lastPostAt,
    this.lastReadSeq = 0,
    this.unreadCount = 0,
    this.stepsCount = 0,
    this.currentActivity = '',
    this.failure,
    this.failureIsQuota = false,
    this.fallbackCount = 0,
    this.failedOverFrom,
  }) : filesOwned = List.unmodifiable(filesOwned);

  final String name;
  final String? sessionId;
  final String agent;
  final String agentLabel;
  final String model;
  final String effort;
  final String? worktreeBranch;
  final String? worktreePath;
  final String? projectPath;
  final List<String> filesOwned;
  final String brief;
  final OrchestratorLiveStatus status;
  final bool paused;
  final bool taskDone;
  final bool merged;
  final bool adopted;
  final bool waitingOnUser;
  final int postsCount;
  final int lastPostSeq;
  final DateTime? lastPostAt;
  final int lastReadSeq;
  final int unreadCount;
  final int stepsCount;
  final String currentActivity;
  final String? failure;
  final bool failureIsQuota;
  final int fallbackCount;
  final String? failedOverFrom;

  /// Whether this member currently holds an active write lock over [filesOwned].
  bool get holdsWriteLock =>
      status != OrchestratorLiveStatus.killed &&
      !taskDone &&
      filesOwned.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorMemberView &&
      other.name == name &&
      other.sessionId == sessionId &&
      other.agent == agent &&
      other.agentLabel == agentLabel &&
      other.model == model &&
      other.effort == effort &&
      other.worktreeBranch == worktreeBranch &&
      other.worktreePath == worktreePath &&
      other.projectPath == projectPath &&
      listEquals(other.filesOwned, filesOwned) &&
      other.brief == brief &&
      other.status == status &&
      other.paused == paused &&
      other.taskDone == taskDone &&
      other.merged == merged &&
      other.adopted == adopted &&
      other.waitingOnUser == waitingOnUser &&
      other.postsCount == postsCount &&
      other.lastPostSeq == lastPostSeq &&
      other.lastPostAt == lastPostAt &&
      other.lastReadSeq == lastReadSeq &&
      other.unreadCount == unreadCount &&
      other.stepsCount == stepsCount &&
      other.currentActivity == currentActivity &&
      other.failure == failure &&
      other.failureIsQuota == failureIsQuota &&
      other.fallbackCount == fallbackCount &&
      other.failedOverFrom == failedOverFrom;

  @override
  int get hashCode => Object.hashAll([
    name,
    sessionId,
    agent,
    agentLabel,
    model,
    effort,
    worktreeBranch,
    worktreePath,
    projectPath,
    Object.hashAll(filesOwned),
    brief,
    status,
    paused,
    taskDone,
    merged,
    adopted,
    waitingOnUser,
    postsCount,
    lastPostSeq,
    lastPostAt,
    lastReadSeq,
    unreadCount,
    stepsCount,
    currentActivity,
    failure,
    failureIsQuota,
    fallbackCount,
    failedOverFrom,
  ]);
}

/// Directed communication edge between two participants derived from `@mention`
/// and `@all` board posts.
@immutable
class OrchestratorEdge {
  const OrchestratorEdge({
    required this.from,
    required this.to,
    this.directCount = 0,
    this.viaAllCount = 0,
  });

  final String from;
  final String to;
  final int directCount;
  final int viaAllCount;

  int get totalCount => directCount + viaAllCount;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorEdge &&
      other.from == from &&
      other.to == to &&
      other.directCount == directCount &&
      other.viaAllCount == viaAllCount;

  @override
  int get hashCode => Object.hash(from, to, directCount, viaAllCount);
}

/// Diagnostic alert emitted by the 0-token stall watchdog when the team settles
/// idle with unclosed/unfinished work or failures.
@immutable
class OrchestratorStallAlert {
  OrchestratorStallAlert({
    required this.seq,
    required this.reason,
    this.targetName,
    required DateTime createdAt,
  }) : createdAt = createdAt.toUtc();

  final int seq;
  final String reason;
  final String? targetName;
  final DateTime createdAt;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorStallAlert &&
      other.seq == seq &&
      other.reason == reason &&
      other.targetName == targetName &&
      other.createdAt == createdAt;

  @override
  int get hashCode => Object.hash(seq, reason, targetName, createdAt);
}

/// Why the main coordinator session stopped and cannot continue automatically.
enum OrchestratorCoordinatorBlockKind { quota, auth }

/// Structured state describing a coordinator turn that ended due to a quota /
/// rate-limit error or authentication / login failure.
@immutable
class OrchestratorCoordinatorBlock {
  OrchestratorCoordinatorBlock({
    required this.kind,
    required this.reason,
    DateTime? resetsAt,
    this.modelId,
    required DateTime detectedAt,
  }) : resetsAt = resetsAt?.toUtc(),
       detectedAt = detectedAt.toUtc();

  final OrchestratorCoordinatorBlockKind kind;
  final String reason;
  final DateTime? resetsAt;
  final String? modelId;
  final DateTime detectedAt;

  bool get isQuota => kind == OrchestratorCoordinatorBlockKind.quota;
  bool get isAuth => kind == OrchestratorCoordinatorBlockKind.auth;

  @override
  bool operator ==(Object other) =>
      other is OrchestratorCoordinatorBlock &&
      other.kind == kind &&
      other.reason == reason &&
      other.resetsAt == resetsAt &&
      other.modelId == modelId &&
      other.detectedAt == detectedAt;

  @override
  int get hashCode => Object.hash(kind, reason, resetsAt, modelId, detectedAt);
}

/// Purely derived snapshot of the entire orchestration board computed by
/// [foldOrchestratorBoard].
@immutable
class OrchestratorSnapshot {
  OrchestratorSnapshot({
    this.title = '',
    this.head = 0,
    this.closed = false,
    this.coordinatorPaused = false,
    List<OrchestratorMemberView> members = const [],
    List<OrchestratorBoardMessage> messages = const [],
    List<OrchestratorEdge> edges = const [],
    this.stallAlert,
    this.coordinatorBlock,
  }) : members = List.unmodifiable(members),
       messages = List.unmodifiable(messages),
       edges = List.unmodifiable(edges);

  const OrchestratorSnapshot._prebuilt({
    required this.title,
    required this.head,
    required this.closed,
    required this.coordinatorPaused,
    required this.members,
    required this.messages,
    required this.edges,
    required this.stallAlert,
    required this.coordinatorBlock,
  });

  static final empty = OrchestratorSnapshot();
  static final Expando<_SnapshotIndex> _indexCache = Expando(
    'orchestrator snapshot index',
  );

  final String title;
  final int head;
  final bool closed;
  final bool coordinatorPaused;
  final List<OrchestratorMemberView> members;
  final List<OrchestratorBoardMessage> messages;
  final List<OrchestratorEdge> edges;
  final OrchestratorStallAlert? stallAlert;
  final OrchestratorCoordinatorBlock? coordinatorBlock;

  _SnapshotIndex get _index =>
      _indexCache[this] ??= _SnapshotIndex.fromMembers(members);

  int get runningCount => _index.runningCount;

  /// Live count of non-adopted (stoppable) members currently streaming.
  /// Matches the member set actually stopped by `stopAllMembers()`.
  int get stoppableRunningCount => _index.stoppableRunningCount;

  int get waitingCount => _index.waitingCount;

  int get pausedCount => _index.pausedCount;

  bool get hasPausedMembers => pausedCount > 0 || coordinatorPaused;

  int get activeMemberCount => _index.activeMemberCount;

  bool get hasRunningUnpausedWorkers => _index.hasRunningUnpausedWorkers;

  int get failedActiveCount => _index.failedActiveCount;

  bool get hasQuotaFailure => _index.hasQuotaFailure;

  OrchestratorMemberView? memberByNameOrSession(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || members.isEmpty) return null;
    if (members.length <= 8) {
      for (final m in members) {
        if (m.name == trimmed) return m;
      }
      for (final m in members) {
        if (m.sessionId != null && m.sessionId == trimmed) return m;
      }
      final lower = trimmed.toLowerCase();
      for (final m in members) {
        if (m.name.toLowerCase() == lower) return m;
      }
      return null;
    }
    return _index.lookup(trimmed);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrchestratorSnapshot &&
          other.title == title &&
          other.head == head &&
          other.closed == closed &&
          other.coordinatorPaused == coordinatorPaused &&
          listEquals(other.members, members) &&
          listEquals(other.messages, messages) &&
          listEquals(other.edges, edges) &&
          other.stallAlert == stallAlert &&
          other.coordinatorBlock == coordinatorBlock;

  @override
  int get hashCode => Object.hash(
    title,
    head,
    closed,
    coordinatorPaused,
    Object.hashAll(members),
    Object.hashAll(messages),
    Object.hashAll(edges),
    stallAlert,
    coordinatorBlock,
  );
}

final class _SnapshotIndex {
  _SnapshotIndex._({
    required this.members,
    required this.runningCount,
    required this.stoppableRunningCount,
    required this.waitingCount,
    required this.pausedCount,
    required this.activeMemberCount,
    required this.hasRunningUnpausedWorkers,
    required this.failedActiveCount,
    required this.hasQuotaFailure,
  });

  factory _SnapshotIndex.fromMembers(List<OrchestratorMemberView> members) {
    var running = 0;
    var stoppableRunning = 0;
    var waiting = 0;
    var paused = 0;
    var active = 0;
    var runningUnpaused = false;
    var failedActive = 0;
    var quotaFailure = false;
    for (final m in members) {
      final isKilled = m.status == OrchestratorLiveStatus.killed;
      if (!isKilled) {
        active++;
        if (m.paused) paused++;
        if (m.failure case final f? when f.trim().isNotEmpty) {
          failedActive++;
          if (m.failureIsQuota) quotaFailure = true;
        }
      }
      if (m.status == OrchestratorLiveStatus.working) {
        running++;
        if (!m.adopted) stoppableRunning++;
        if (!m.paused) runningUnpaused = true;
      } else if (m.status == OrchestratorLiveStatus.waiting) {
        waiting++;
      }
    }
    return _SnapshotIndex._(
      members: members,
      runningCount: running,
      stoppableRunningCount: stoppableRunning,
      waitingCount: waiting,
      pausedCount: paused,
      activeMemberCount: active,
      hasRunningUnpausedWorkers: runningUnpaused,
      failedActiveCount: failedActive,
      hasQuotaFailure: quotaFailure,
    );
  }

  final List<OrchestratorMemberView> members;
  final int runningCount;
  final int stoppableRunningCount;
  final int waitingCount;
  final int pausedCount;
  final int activeMemberCount;
  final bool hasRunningUnpausedWorkers;
  final int failedActiveCount;
  final bool hasQuotaFailure;

  Map<String, OrchestratorMemberView>? _byExact;
  Map<String, OrchestratorMemberView>? _bySession;
  Map<String, OrchestratorMemberView>? _byLower;

  OrchestratorMemberView? lookup(String trimmed) {
    var byExact = _byExact;
    if (byExact == null) {
      byExact = <String, OrchestratorMemberView>{};
      final bySession = <String, OrchestratorMemberView>{};
      final byLower = <String, OrchestratorMemberView>{};
      for (final m in members) {
        byExact.putIfAbsent(m.name, () => m);
        if (m.sessionId case final sid?) {
          bySession.putIfAbsent(sid, () => m);
        }
        byLower.putIfAbsent(m.name.toLowerCase(), () => m);
      }
      _byExact = byExact;
      _bySession = bySession;
      _byLower = byLower;
    }
    return byExact[trimmed] ??
        _bySession![trimmed] ??
        _byLower![trimmed.toLowerCase()];
  }
}

/// Maximum number of live (open, non-`paused`, non-`killed`) teammates an
/// `isAll` broadcast may wake directly — including recently `[done]` teammates
/// still open in memory so small teams keep natural all-hands sync.
///
/// Boards with more than [orchestratorAllBroadcastCap] live candidates first
/// narrow to active (`!taskDone`) teammates; if active targets still exceed
/// this cap, the broadcast fan-out is rejected so the caller addresses specific
/// `@name` targets instead.
const int orchestratorAllBroadcastCap = 8;

/// Delivery plan for an `isAll` broadcast across [members] (already projected
/// with live `status` and `taskDone`).
///
/// Always excludes [from], `killed`, `paused`, and `stopped` members. Live and
/// active candidate counts are evaluated **before** removing
/// [explicitMentions] so combining `@all` with `@name` on a large board cannot
/// bypass [orchestratorAllBroadcastCap].
({
  List<String> targetNames,
  List<String> skippedDone,
  List<String> skippedStopped,
  List<String> skippedOverCap,
  int liveCandidateCount,
  int activeCandidateCount,
  bool narrowedToActive,
  bool rejectedOverCap,
})
planOrchestratorBroadcast({
  required Iterable<OrchestratorMemberView> members,
  required String from,
  required bool isDone,
  Set<String> explicitMentions = const {},
}) {
  if (isDone) {
    return (
      targetNames: const [],
      skippedDone: const [],
      skippedStopped: const [],
      skippedOverCap: const [],
      liveCandidateCount: 0,
      activeCandidateCount: 0,
      narrowedToActive: false,
      rejectedOverCap: false,
    );
  }
  final explicitLower = {for (final n in explicitMentions) n.toLowerCase()};
  final live = <OrchestratorMemberView>[];
  final skippedStopped = <String>[];
  for (final m in members) {
    if (m.name == from) continue;
    if (m.status == OrchestratorLiveStatus.killed || m.paused) continue;
    if (m.status == OrchestratorLiveStatus.stopped) {
      if (!explicitLower.contains(m.name.toLowerCase())) {
        skippedStopped.add(m.name);
      }
      continue;
    }
    live.add(m);
  }
  if (live.length <= orchestratorAllBroadcastCap) {
    return (
      targetNames: [
        for (final m in live)
          if (!explicitLower.contains(m.name.toLowerCase())) m.name,
      ],
      skippedDone: const [],
      skippedStopped: skippedStopped,
      skippedOverCap: const [],
      liveCandidateCount: live.length,
      activeCandidateCount: live.where((m) => !m.taskDone).length,
      narrowedToActive: false,
      rejectedOverCap: false,
    );
  }
  final active = <OrchestratorMemberView>[];
  final skippedDone = <String>[];
  for (final m in live) {
    if (m.taskDone) {
      if (!explicitLower.contains(m.name.toLowerCase())) {
        skippedDone.add(m.name);
      }
    } else {
      active.add(m);
    }
  }
  if (active.length > orchestratorAllBroadcastCap) {
    return (
      targetNames: const [],
      skippedDone: skippedDone,
      skippedStopped: skippedStopped,
      skippedOverCap: [
        for (final m in active)
          if (!explicitLower.contains(m.name.toLowerCase())) m.name,
      ],
      liveCandidateCount: live.length,
      activeCandidateCount: active.length,
      narrowedToActive: false,
      rejectedOverCap: true,
    );
  }
  return (
    targetNames: [
      for (final m in active)
        if (!explicitLower.contains(m.name.toLowerCase())) m.name,
    ],
    skippedDone: skippedDone,
    skippedStopped: skippedStopped,
    skippedOverCap: const [],
    liveCandidateCount: live.length,
    activeCandidateCount: active.length,
    narrowedToActive: skippedDone.isNotEmpty,
    rejectedOverCap: false,
  );
}

/// Whether [msg] counts as an unread message for [participant] when
/// `msg.seq > readSeq`.
///
/// Excludes [participant]'s own messages, board close events, coordinator's
/// board-closing `[done]` summary (without explicit `@mentions`), private
/// spawn briefs belonging to unrelated peers, posts targeted exclusively at
/// already-killed members, and non-targeted broadcasts that did not actually
/// target [participant] (using persisted `broadcastTargets` when available).
bool isOrchestratorMessageUnreadFor(
  OrchestratorBoardMessage msg,
  String participant, {
  Set<String> killedMembers = const {},
  bool recipientTaskDone = false,
  bool recipientStopped = false,
}) {
  if (msg.from == participant) return false;
  if (msg.isClose) return false;
  if (isOrchestratorSystemName(msg.from) &&
      participant != orchestratorCoordinatorName) {
    return false;
  }
  if (msg.from == orchestratorCoordinatorName &&
      msg.isDone &&
      msg.mentions.isEmpty) {
    return false;
  }
  if (msg.isBrief) {
    if (participant == orchestratorCoordinatorName) return false;
    return msg.mentions.any(
      (target) => target.toLowerCase() == participant.toLowerCase(),
    );
  }
  final explicitlyMentioned = msg.mentions.any(
    (target) => target.toLowerCase() == participant.toLowerCase(),
  );
  if (msg.isAll && !explicitlyMentioned) {
    if (participant != orchestratorCoordinatorName) {
      if (msg.isDone) return false;
      if (msg.broadcastTargets != null) {
        return msg.broadcastTargets!.any(
          (target) => target.toLowerCase() == participant.toLowerCase(),
        );
      }
      if (recipientTaskDone || recipientStopped) return false;
    }
  }
  if (!msg.isAll &&
      msg.mentions.isNotEmpty &&
      killedMembers.isNotEmpty &&
      msg.mentions.every(
        (target) => killedMembers.any(
          (killed) => killed.toLowerCase() == target.toLowerCase(),
        ),
      )) {
    return false;
  }
  return true;
}

/// Parses `@mentions`, shard prefixes (`@worker` -> `worker-1`, `worker-2`),
/// `@指挥官`/`@coordinator`, `@all`, and leading `[done]` completion markers.
///
/// Fenced code blocks (```` ```...``` ```` / `~~~...~~~`) and inline backtick
/// code spans (`` `...` ``) are stripped before extracting mentions, and
/// slash-delimited tokens (e.g. `@all/@worker`, `foo/@all`) are ignored so
/// prose or code examples never accidentally trigger broadcasts.
abstract final class OrchestratorMentions {
  static final RegExp _mentionPattern = RegExp(
    r'(?:^|(?<![A-Za-z0-9_./／]))@([\p{L}\p{N}_-]+)(?![\p{L}\p{N}_\-/／])',
    unicode: true,
  );

  static final RegExp _donePattern = RegExp(
    r'^\s*(?:@[\p{L}\p{N}_-]+\s*[,，]?\s*)*\[done\](?:\s|$|[:：,，.。!！])',
    unicode: true,
    caseSensitive: false,
  );

  static final RegExp _asciiAlnum = RegExp(r'^[A-Za-z0-9_-]$');
  static final RegExp _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})');

  /// Removes fenced code blocks and inline backtick code spans, replacing each
  /// stripped region with whitespace so adjacent tokens do not merge.
  static String stripCodeSpans(String text) {
    if (!text.contains('`') && !text.contains('~')) return text;

    // Pass 1: strip fenced code blocks (CommonMark ``` or ~~~ fences).
    final lines = text.split('\n');
    final outsideFences = StringBuffer();
    String? activeFenceChar;
    var activeFenceLen = 0;

    for (var idx = 0; idx < lines.length; idx++) {
      final rawLine = lines[idx];
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      if (idx > 0) outsideFences.write('\n');

      if (activeFenceChar != null) {
        final trimmedLeft = _stripUpToThreeLeadingSpaces(line);
        var run = 0;
        while (run < trimmedLeft.length &&
            trimmedLeft[run] == activeFenceChar) {
          run++;
        }
        final rest = trimmedLeft.substring(run);
        if (run >= activeFenceLen && rest.trim().isEmpty) {
          activeFenceChar = null;
          activeFenceLen = 0;
        }
        outsideFences.write(' ');
        continue;
      }

      final match = _fenceOpen.firstMatch(line);
      if (match != null) {
        final fence = match.group(1)!;
        final fenceChar = fence[0];
        final info = line.substring(match.end);
        // Backtick info strings cannot contain backticks (CommonMark spec);
        // otherwise it is an inline code span on this line, not a fenced block.
        if (fenceChar != '`' || !info.contains('`')) {
          activeFenceChar = fenceChar;
          activeFenceLen = fence.length;
          outsideFences.write(' ');
          continue;
        }
      }
      outsideFences.write(line);
    }

    final noFences = outsideFences.toString();
    if (!noFences.contains('`')) return noFences;

    // Pass 2: strip inline backtick code spans (`...`, ``...``, etc.).
    final out = StringBuffer();
    var i = 0;
    final len = noFences.length;
    while (i < len) {
      if (noFences.codeUnitAt(i) != 0x60 /* ` */ ) {
        out.writeCharCode(noFences.codeUnitAt(i));
        i++;
        continue;
      }
      var tickCount = 0;
      while (i + tickCount < len &&
          noFences.codeUnitAt(i + tickCount) == 0x60) {
        tickCount++;
      }
      // Search for a matching closing run of exact length `tickCount`.
      var j = i + tickCount;
      var closeStart = -1;
      while (j < len) {
        if (noFences.codeUnitAt(j) == 0x60) {
          var run = 0;
          while (j + run < len && noFences.codeUnitAt(j + run) == 0x60) {
            run++;
          }
          if (run == tickCount) {
            closeStart = j;
            break;
          }
          j += run;
        } else {
          j++;
        }
      }
      if (closeStart >= 0) {
        out.write(' ');
        i = closeStart + tickCount;
      } else {
        // Unmatched backticks are literal characters.
        out.write(noFences.substring(i, i + tickCount));
        i += tickCount;
      }
    }
    return out.toString();
  }

  static String _stripUpToThreeLeadingSpaces(String line) {
    var i = 0;
    while (i < line.length && i < 3 && line.codeUnitAt(i) == 0x20) {
      i++;
    }
    return i == 0 ? line : line.substring(i);
  }

  /// Extracts canonical mentioned participant names and whether `@all` is set.
  static ({List<String> mentions, bool isAll}) parse(
    String text,
    Iterable<String> rosterNames,
  ) {
    final detailed = parseDetailed(text, rosterNames);
    return (mentions: detailed.mentions, isAll: detailed.isAll);
  }

  /// Extracts canonical mentioned participant names, `@all`, and any unmatched
  /// `@tokens` (outside code blocks/inline code spans).
  static ({List<String> mentions, bool isAll, List<String> unknown})
  parseDetailed(String text, Iterable<String> rosterNames) {
    final cleaned = stripCodeSpans(text);
    final roster = <String>[
      for (final r in rosterNames)
        if (r.trim().isNotEmpty) r.trim(),
    ];
    final lowerToRoster = <String, String>{
      for (final name in roster) name.toLowerCase(): name,
    };

    final mentions = <String>[];
    final seen = <String>{};
    final unknown = <String>[];
    final seenUnknown = <String>{};
    var isAll = false;

    void addMention(String name) {
      if (seen.add(name.toLowerCase())) {
        mentions.add(name);
      }
    }

    void addUnknown(String token) {
      if (seenUnknown.add(token.toLowerCase())) {
        unknown.add(token);
      }
    }

    for (final match in _mentionPattern.allMatches(cleaned)) {
      final token = match.group(1);
      if (token == null || token.isEmpty) continue;
      final lower = token.toLowerCase();

      if (lower == 'all' || token == '所有人' || token == '全体') {
        isAll = true;
        continue;
      }
      if (lower == 'coordinator' || token == orchestratorCoordinatorName) {
        addMention(orchestratorCoordinatorName);
        continue;
      }
      if (lowerToRoster[lower] case final exact?) {
        addMention(exact);
        continue;
      }

      // Numbered shard prefix match (e.g. `@worker` -> `worker-1`, `worker-2`).
      final shardPattern = RegExp(
        '^${RegExp.escape(lower)}-\\d+\$',
        caseSensitive: false,
      );
      final shards = [
        for (final name in roster)
          if (shardPattern.hasMatch(name.toLowerCase())) name,
      ];
      if (shards.isNotEmpty) {
        for (final shard in shards) {
          addMention(shard);
        }
        continue;
      }

      // CJK / punctuation-free suffix boundary fallback (e.g. `@前端请检查` ->
      // `前端`, without matching `@front` inside `@frontend`).
      final candidates = <String>[
        ...roster,
        orchestratorCoordinatorName,
        'coordinator',
        'all',
      ]..sort((a, b) => b.length.compareTo(a.length));

      var matchedFallback = false;
      for (final candidate in candidates) {
        final candLower = candidate.toLowerCase();
        if (lower.length <= candLower.length || !lower.startsWith(candLower)) {
          continue;
        }
        final nextChar = token[candidate.length];
        final candidateHasNonAscii = candidate.runes.any((r) => r > 0x7F);
        final nextIsAsciiWord = _asciiAlnum.hasMatch(nextChar);
        if (!candidateHasNonAscii && nextIsAsciiWord) continue;

        if (candLower == 'all') {
          isAll = true;
        } else if (candLower == 'coordinator' ||
            candidate == orchestratorCoordinatorName) {
          addMention(orchestratorCoordinatorName);
        } else {
          addMention(candidate);
        }
        matchedFallback = true;
        break;
      }

      if (!matchedFallback) {
        addUnknown(token);
      }
    }

    return (
      mentions: List.unmodifiable(mentions),
      isAll: isAll,
      unknown: List.unmodifiable(unknown),
    );
  }

  /// Whether [text] begins with optional `@mentions` followed by `[done]`.
  static bool isDoneMessage(String text) => _donePattern.hasMatch(text);
}

class _MutableMember {
  _MutableMember({
    required this.name,
    this.sessionId,
    required this.agent,
    required this.agentLabel,
    this.model = '',
    this.effort = '',
    this.worktreeBranch,
    this.worktreePath,
    this.projectPath,
    List<String> filesOwned = const [],
    this.brief = '',
    this.adopted = false,
    required this.spawnSeq,
  }) : filesOwned = List<String>.of(filesOwned);

  final String name;
  String? sessionId;
  String agent;
  String agentLabel;
  String model;
  String effort;
  String? worktreeBranch;
  String? worktreePath;
  String? projectPath;
  List<String> filesOwned;
  String brief;
  bool adopted;
  final int spawnSeq;

  bool killed = false;
  bool paused = false;
  bool taskDone = false;
  bool merged = false;
  int postsCount = 0;
  int lastPostSeq = 0;
  DateTime? lastPostAt;
  int fallbackCount = 0;
  String? failedOverFrom;
}

bool _isMessageUnreadForPrecomputed(
  OrchestratorBoardMessage msg,
  String participant,
  String participantLower, {
  Set<String> killedMembersLower = const {},
  bool recipientTaskDone = false,
  bool recipientStopped = false,
}) {
  if (msg.from == participant) return false;
  if (msg.isClose) return false;
  if (isOrchestratorSystemName(msg.from) &&
      participant != orchestratorCoordinatorName) {
    return false;
  }
  if (msg.from == orchestratorCoordinatorName &&
      msg.isDone &&
      msg.mentions.isEmpty) {
    return false;
  }
  if (msg.isBrief) {
    if (participant == orchestratorCoordinatorName) return false;
    for (final target in msg.mentions) {
      if (target.toLowerCase() == participantLower) return true;
    }
    return false;
  }
  var explicitlyMentioned = false;
  for (final target in msg.mentions) {
    if (target.toLowerCase() == participantLower) {
      explicitlyMentioned = true;
      break;
    }
  }
  if (msg.isAll && !explicitlyMentioned) {
    if (participant != orchestratorCoordinatorName) {
      if (msg.isDone) return false;
      if (msg.broadcastTargets != null) {
        for (final target in msg.broadcastTargets!) {
          if (target.toLowerCase() == participantLower) return true;
        }
        return false;
      }
      if (recipientTaskDone || recipientStopped) return false;
    }
  }
  if (!msg.isAll && msg.mentions.isNotEmpty && killedMembersLower.isNotEmpty) {
    var allKilled = true;
    for (final target in msg.mentions) {
      if (!killedMembersLower.contains(target.toLowerCase())) {
        allKilled = false;
        break;
      }
    }
    if (allKilled) return false;
  }
  return true;
}

/// First index in strictly-ascending [messages] with `msg.seq > seq`.
int _firstMessageIndexAfterSeq(
  List<OrchestratorBoardMessage> messages,
  int seq,
) {
  var lo = 0;
  var hi = messages.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (messages[mid].seq <= seq) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Incremental, event-sourced reducer backing [foldOrchestratorBoard] and
/// [OrchestratorRuntime].
///
/// Separates event-derived state (`messages`, `edges`, folded member state)
/// from live thread probes so high-frequency live activity ticks reuse exact
/// immutable [messages] and [edges] list references and cached unread counts
/// without replaying the entire board event log.
final class OrchestratorEventFolder {
  String _title = '';
  int _head = 0;
  bool _closed = false;
  bool _coordinatorPaused = false;

  final List<String> _memberOrder = [];
  final Map<String, _MutableMember> _membersByName = {};
  final Map<String, _MutableMember> _membersByLower = {};
  final Map<String, _MutableMember> _membersBySession = {};
  final List<OrchestratorBoardMessage> _messages = [];
  final Map<(String, String), ({int direct, int viaAll})> _edgeMap = {};

  bool _messagesSortedBySeq = true;
  bool _hasLegacyAll = false;
  bool _edgesDirty = false;
  bool _messagesDirty = true;
  bool _edgesListDirty = true;
  bool _killedDirty = true;

  List<OrchestratorBoardMessage> _frozenMessages = const [];
  List<OrchestratorEdge> _frozenEdges = const [];
  Set<String> _killedLower = const {};
  final Map<(String, int, bool), int> _unreadCache = {};

  /// Clears all folded state back to an empty board.
  void clear() {
    _title = '';
    _head = 0;
    _closed = false;
    _coordinatorPaused = false;
    _memberOrder.clear();
    _membersByName.clear();
    _membersByLower.clear();
    _membersBySession.clear();
    _messages.clear();
    _edgeMap.clear();
    _messagesSortedBySeq = true;
    _hasLegacyAll = false;
    _edgesDirty = false;
    _messagesDirty = false;
    _edgesListDirty = false;
    _killedDirty = false;
    _frozenMessages = const [];
    _frozenEdges = const [];
    _killedLower = const {};
    _unreadCache.clear();
  }

  /// Applies [events] in order.
  void applyAll(Iterable<OrchestratorEvent> events) {
    for (final event in events) {
      apply(event);
    }
  }

  _MutableMember? _findMember(String? nameOrSession) {
    final trimmed = nameOrSession?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (_membersByName[trimmed] case final exact?) return exact;
    final lower = trimmed.toLowerCase();
    if (_membersByLower[lower] case final byLower?) return byLower;
    if (_membersBySession[trimmed] case final bySession?) return bySession;
    return null;
  }

  void _indexMember(_MutableMember member) {
    _membersByName[member.name] = member;
    _membersByLower[member.name.toLowerCase()] = member;
    if (member.sessionId case final sid? when sid.isNotEmpty) {
      _membersBySession[sid] = member;
    }
  }

  void _unindexMember(_MutableMember member) {
    if (identical(_membersByName[member.name], member)) {
      _membersByName.remove(member.name);
    }
    final lower = member.name.toLowerCase();
    if (identical(_membersByLower[lower], member)) {
      _membersByLower.remove(lower);
    }
    if (member.sessionId case final sid? when sid.isNotEmpty) {
      if (identical(_membersBySession[sid], member)) {
        _membersBySession.remove(sid);
      }
    }
  }

  void _appendMessage(OrchestratorBoardMessage msg) {
    if (_messages.isNotEmpty && msg.seq < _messages.last.seq) {
      _messagesSortedBySeq = false;
    }
    _messages.add(msg);
    _messagesDirty = true;
    _unreadCache.clear();

    if (isOrchestratorSystemName(msg.from)) return;
    if (msg.isAll && !msg.isDone && msg.broadcastTargets == null) {
      _hasLegacyAll = true;
      _edgesDirty = true;
      _edgesListDirty = true;
      return;
    }
    if (_edgesDirty) return;
    final edgeMutated = _recordEdgesForMessage(msg);
    if (edgeMutated) {
      _edgesListDirty = true;
    }
  }

  bool _recordEdgesForMessage(OrchestratorBoardMessage msg) {
    if (isOrchestratorSystemName(msg.from)) return false;
    var mutated = false;
    final directTargets = <String>{};
    for (final to in msg.mentions) {
      if (to == msg.from) continue;
      directTargets.add(to);
      final key = (msg.from, to);
      final cur = _edgeMap[key] ?? (direct: 0, viaAll: 0);
      _edgeMap[key] = (direct: cur.direct + 1, viaAll: cur.viaAll);
      mutated = true;
    }
    if (msg.isAll && !msg.isDone) {
      final viaAllTargets = <String>[
        if (msg.broadcastTargets != null) ...[
          if (msg.from != orchestratorCoordinatorName)
            orchestratorCoordinatorName,
          ...msg.broadcastTargets!,
        ] else ...[
          orchestratorCoordinatorName,
          ..._memberOrder,
        ],
      ];
      for (final participant in viaAllTargets) {
        if (participant == msg.from || directTargets.contains(participant)) {
          continue;
        }
        final key = (msg.from, participant);
        final cur = _edgeMap[key] ?? (direct: 0, viaAll: 0);
        _edgeMap[key] = (direct: cur.direct, viaAll: cur.viaAll + 1);
        mutated = true;
      }
    }
    return mutated;
  }

  /// Incrementally applies a single [OrchestratorEvent] to the folded state.
  void apply(OrchestratorEvent event) {
    if (event.seq > _head) _head = event.seq;
    switch (event.type) {
      case OrchestratorEventType.title:
        final nextTitle = event.title?.trim() ?? '';
        if (nextTitle.isNotEmpty) _title = nextTitle;

      case OrchestratorEventType.spawn:
        _closed = false;
        final rawName = event.name?.trim() ?? '';
        if (rawName.isEmpty) break;
        final agentId = canonicalOrchestratorAgentId(
          event.agent ?? 'claude-code',
        );
        final existing = _findMember(rawName);
        var resolvedName = rawName;
        if (existing != null && !existing.killed) {
          // Never silently drop a live active member if a duplicate spawn
          // event ever lands in the log: preserve the active member and
          // disambiguate the colliding entry.
          final rawLower = rawName.toLowerCase();
          var suffix = 2;
          while (_membersByLower.containsKey('$rawLower-$suffix')) {
            suffix++;
          }
          resolvedName = '$rawName-$suffix';
        }
        final member = _MutableMember(
          name: resolvedName,
          sessionId: event.sessionId?.trim().isNotEmpty == true
              ? event.sessionId!.trim()
              : null,
          agent: agentId,
          agentLabel: defaultOrchestratorAgentLabel(agentId),
          model: event.model?.trim() ?? '',
          effort: event.effort?.trim() ?? '',
          worktreeBranch: event.worktreeBranch?.trim().isNotEmpty == true
              ? event.worktreeBranch!.trim()
              : null,
          worktreePath: event.worktreePath?.trim().isNotEmpty == true
              ? event.worktreePath!.trim()
              : null,
          projectPath: event.projectPath?.trim().isNotEmpty == true
              ? event.projectPath!.trim()
              : null,
          filesOwned: [
            for (final f in event.filesOwned)
              if (normalizeOrchestratorScopePath(f).isNotEmpty)
                normalizeOrchestratorScopePath(f),
          ],
          brief: event.brief?.trim() ?? '',
          adopted: event.adopted,
          spawnSeq: event.seq,
        );
        if (existing != null && existing.killed) {
          _unindexMember(existing);
          _killedDirty = true;
          if (existing.name != resolvedName) {
            final idx = _memberOrder.indexOf(existing.name);
            if (idx >= 0) {
              _memberOrder[idx] = resolvedName;
            } else {
              _memberOrder.add(resolvedName);
            }
          }
        } else if (!_membersByName.containsKey(resolvedName)) {
          _memberOrder.add(resolvedName);
        }
        _indexMember(member);
        if (_hasLegacyAll) {
          _edgesDirty = true;
          _edgesListDirty = true;
        }
        _unreadCache.clear();

        final from = (event.from != null && event.from!.trim().isNotEmpty)
            ? event.from!.trim()
            : orchestratorCoordinatorName;
        final briefText = (event.brief ?? event.text ?? '').trim();
        _appendMessage(
          OrchestratorBoardMessage(
            seq: event.seq,
            ts: event.ts,
            from: from,
            text: briefText.isEmpty ? 'Spawned $resolvedName' : briefText,
            mentions: [resolvedName],
            isBrief: true,
          ),
        );

      case OrchestratorEventType.post:
        final from = (event.from != null && event.from!.trim().isNotEmpty)
            ? event.from!.trim()
            : orchestratorCoordinatorName;
        final text = event.text ?? '';
        if (!event.isDone) {
          _closed = false;
        }
        final sender = isOrchestratorSystemName(from)
            ? null
            : _findMember(from);
        if (sender != null) {
          sender.postsCount += 1;
          sender.lastPostSeq = event.seq;
          sender.lastPostAt = event.ts;
          if (event.isDone) {
            sender.taskDone = true;
          }
        }
        // Broadcast (`isAll`) resets `taskDone = false` strictly from the
        // persisted `event.broadcastTargets` list recorded at post time so
        // replay is 100% deterministic offline and never depends on live
        // probes. Legacy logs (`broadcastTargets == null`) and `[done]` posts
        // never reopen `taskDone`.
        if (event.isAll && !event.isDone && event.broadcastTargets != null) {
          for (final targetName in event.broadcastTargets!) {
            final target = _findMember(targetName);
            if (target != null &&
                !target.killed &&
                !target.paused &&
                target.name != from &&
                target.taskDone) {
              target.taskDone = false;
            }
          }
        }
        // Explicit direct `@mention` always wakes its target and resets
        // `taskDone = false`.
        for (final targetName in event.mentions) {
          final target = _findMember(targetName);
          if (target != null &&
              !target.killed &&
              !target.paused &&
              target.name != from &&
              target.taskDone) {
            target.taskDone = false;
          }
        }
        _appendMessage(
          OrchestratorBoardMessage(
            seq: event.seq,
            ts: event.ts,
            from: from,
            text: text,
            mentions: event.mentions,
            isAll: event.isAll,
            isDone: event.isDone,
            broadcastTargets: event.broadcastTargets,
          ),
        );

      case OrchestratorEventType.model:
        final target = _findMember(event.name ?? event.sessionId);
        if (target == null) break;
        final prevModelDesc = formatOrchestratorShortModel(target.model);
        final prevFrom = prevModelDesc.isNotEmpty
            ? '${target.agentLabel}/$prevModelDesc'
            : target.agentLabel;
        if (event.agent != null && event.agent!.trim().isNotEmpty) {
          target.agent = canonicalOrchestratorAgentId(event.agent!);
          target.agentLabel = defaultOrchestratorAgentLabel(target.agent);
        }
        if (event.model != null && event.model!.trim().isNotEmpty) {
          target.model = event.model!.trim();
        }
        if (event.effort != null) {
          target.effort = event.effort!.trim();
        }
        if (event.sessionId != null && event.sessionId!.trim().isNotEmpty) {
          final nextSid = event.sessionId!.trim();
          if (target.sessionId case final oldSid?
              when oldSid.isNotEmpty &&
                  identical(_membersBySession[oldSid], target)) {
            _membersBySession.remove(oldSid);
          }
          target.sessionId = nextSid;
          _membersBySession[nextSid] = target;
        }
        if (event.reason != null && event.reason!.trim().isNotEmpty) {
          target.fallbackCount += 1;
          target.failedOverFrom = prevFrom;
        }

      case OrchestratorEventType.pause:
        final rawTarget = (event.name ?? event.sessionId ?? '').trim();
        final lowerTarget = rawTarget.toLowerCase();
        if (rawTarget.isEmpty || lowerTarget == 'all') {
          _coordinatorPaused = true;
          for (final m in _membersByName.values) {
            if (!m.killed) m.paused = true;
          }
        } else if (lowerTarget == 'workers') {
          for (final m in _membersByName.values) {
            if (!m.killed) m.paused = true;
          }
        } else if (rawTarget == orchestratorCoordinatorName ||
            lowerTarget == 'coordinator') {
          _coordinatorPaused = true;
        } else {
          final target = _findMember(rawTarget);
          if (target != null && !target.killed) {
            target.paused = true;
          }
        }

      case OrchestratorEventType.resume:
        final rawTarget = (event.name ?? event.sessionId ?? '').trim();
        final lowerTarget = rawTarget.toLowerCase();
        final hasSteering = event.text != null && event.text!.trim().isNotEmpty;
        if (rawTarget.isEmpty || lowerTarget == 'all') {
          _coordinatorPaused = false;
          for (final m in _membersByName.values) {
            if (!m.killed && m.paused) {
              m.paused = false;
              if (hasSteering) {
                m.taskDone = false;
                _unreadCache.clear();
              }
            }
          }
        } else if (lowerTarget == 'workers') {
          for (final m in _membersByName.values) {
            if (!m.killed && m.paused) {
              m.paused = false;
              if (hasSteering) {
                m.taskDone = false;
                _unreadCache.clear();
              }
            }
          }
        } else if (rawTarget == orchestratorCoordinatorName ||
            lowerTarget == 'coordinator') {
          _coordinatorPaused = false;
        } else {
          final target = _findMember(rawTarget);
          if (target != null && !target.killed) {
            target.paused = false;
            if (hasSteering) {
              target.taskDone = false;
              _unreadCache.clear();
            }
          }
        }

      case OrchestratorEventType.merge:
        final target = _findMember(event.name ?? event.sessionId);
        if (target != null) {
          target.merged = true;
        }

      case OrchestratorEventType.kill:
        final target = _findMember(event.name ?? event.sessionId);
        if (target != null) {
          if (!target.killed) {
            target.killed = true;
            _killedDirty = true;
            _unreadCache.clear();
          }
          target.paused = false;
        }

      case OrchestratorEventType.close:
        _closed = true;
        final closeText = (event.summary ?? event.text ?? '').trim();
        if (closeText.isNotEmpty) {
          _appendMessage(
            OrchestratorBoardMessage(
              seq: event.seq,
              ts: event.ts,
              from: (event.from != null && event.from!.trim().isNotEmpty)
                  ? event.from!.trim()
                  : orchestratorCoordinatorName,
              text: closeText,
              isDone: true,
              isClose: true,
            ),
          );
        }
    }
  }

  List<OrchestratorBoardMessage> _ensureFrozenMessages() {
    if (_messagesDirty) {
      _frozenMessages = _messages.isEmpty
          ? const []
          : List<OrchestratorBoardMessage>.unmodifiable(_messages);
      _messagesDirty = false;
    }
    return _frozenMessages;
  }

  List<OrchestratorEdge> _ensureFrozenEdges() {
    if (_edgesDirty) {
      _edgeMap.clear();
      for (final msg in _messages) {
        _recordEdgesForMessage(msg);
      }
      _edgesDirty = false;
      _edgesListDirty = true;
    }
    if (_edgesListDirty) {
      if (_edgeMap.isEmpty) {
        _frozenEdges = const [];
      } else {
        final built =
            [
              for (final MapEntry(key: (from, to), value: counts)
                  in _edgeMap.entries)
                OrchestratorEdge(
                  from: from,
                  to: to,
                  directCount: counts.direct,
                  viaAllCount: counts.viaAll,
                ),
            ]..sort((a, b) {
              final byFrom = a.from.compareTo(b.from);
              return byFrom != 0 ? byFrom : a.to.compareTo(b.to);
            });
        _frozenEdges = List<OrchestratorEdge>.unmodifiable(built);
      }
      _edgesListDirty = false;
    }
    return _frozenEdges;
  }

  Set<String> _ensureKilledLower() {
    if (_killedDirty) {
      final killed = <String>{};
      for (final m in _membersByName.values) {
        if (m.killed) killed.add(m.name.toLowerCase());
      }
      _killedLower = killed;
      _killedDirty = false;
    }
    return _killedLower;
  }

  /// Projects an immutable [OrchestratorSnapshot] by overlaying live probes,
  /// read cursors, and alerts onto the cached event-folded base.
  OrchestratorSnapshot project({
    OrchestratorLiveProbe Function(String name, String? sessionId)? probeMember,
    Map<String, int> lastReadSeq = const {},
    Map<String, String> liveSessionIds = const {},
    OrchestratorStallAlert? stallAlert,
    OrchestratorCoordinatorBlock? coordinatorBlock,
  }) {
    final messages = _ensureFrozenMessages();
    final edges = _ensureFrozenEdges();
    final killedLower = _ensureKilledLower();

    final members = <OrchestratorMemberView>[];
    for (final name in _memberOrder) {
      final m = _membersByName[name]!;
      final resolvedSessionId = liveSessionIds[name] ?? m.sessionId;
      final probe = m.killed
          ? OrchestratorLiveProbe.empty
          : (probeMember?.call(name, resolvedSessionId) ??
                OrchestratorLiveProbe.empty);
      final status = m.killed
          ? OrchestratorLiveStatus.killed
          : (!probe.isOpen
                ? OrchestratorLiveStatus.stopped
                : (probe.isStreaming
                      ? OrchestratorLiveStatus.working
                      : OrchestratorLiveStatus.waiting));

      // Expose the member's real read cursor (initialized to its own spawnSeq,
      // never inflated by lastPostSeq so earlier unread peer posts stay visible).
      final effectiveReadSeq = math.max(lastReadSeq[name] ?? 0, m.spawnSeq);
      var unread = 0;
      if (!m.killed && messages.isNotEmpty) {
        final isStopped = status == OrchestratorLiveStatus.stopped;
        final cacheKey = (name, effectiveReadSeq, isStopped);
        final cachedUnread = _unreadCache[cacheKey];
        if (cachedUnread != null) {
          unread = cachedUnread;
        } else {
          final lowerName = name.toLowerCase();
          final startIdx = _messagesSortedBySeq
              ? _firstMessageIndexAfterSeq(messages, effectiveReadSeq)
              : 0;
          for (var i = startIdx; i < messages.length; i++) {
            final msg = messages[i];
            if (msg.seq > effectiveReadSeq &&
                _isMessageUnreadForPrecomputed(
                  msg,
                  name,
                  lowerName,
                  killedMembersLower: killedLower,
                  recipientTaskDone: m.taskDone,
                  recipientStopped: isStopped,
                )) {
              unread++;
            }
          }
          _unreadCache[cacheKey] = unread;
        }
      }

      members.add(
        OrchestratorMemberView(
          name: name,
          sessionId: resolvedSessionId,
          agent: m.agent,
          agentLabel: m.agentLabel,
          model: m.model,
          effort: m.effort,
          worktreeBranch: m.worktreeBranch,
          worktreePath: m.worktreePath,
          projectPath: m.projectPath,
          filesOwned: m.filesOwned,
          brief: m.brief,
          status: status,
          paused: m.killed ? false : m.paused,
          taskDone: m.taskDone,
          merged: m.merged,
          adopted: m.adopted,
          waitingOnUser: probe.waitingOnUser,
          postsCount: m.postsCount,
          lastPostSeq: m.lastPostSeq,
          lastPostAt: m.lastPostAt,
          lastReadSeq: effectiveReadSeq,
          unreadCount: unread,
          stepsCount: probe.stepsCount,
          currentActivity: probe.currentActivity,
          failure: probe.failure,
          failureIsQuota: probe.failureIsQuota,
          fallbackCount: m.fallbackCount,
          failedOverFrom: m.failedOverFrom,
        ),
      );
    }

    return OrchestratorSnapshot._prebuilt(
      title: _title,
      head: _head,
      closed: _closed,
      coordinatorPaused: _coordinatorPaused,
      members: members.isEmpty
          ? const []
          : List<OrchestratorMemberView>.unmodifiable(members),
      messages: messages,
      edges: edges,
      stallAlert: stallAlert,
      coordinatorBlock: coordinatorBlock,
    );
  }
}

/// Pure reducer projecting an append-only list of [OrchestratorEvent]s plus
/// live probes and reader cursors into an immutable [OrchestratorSnapshot].
OrchestratorSnapshot foldOrchestratorBoard(
  List<OrchestratorEvent> events, {
  OrchestratorLiveProbe Function(String name, String? sessionId)? probeMember,
  Map<String, int> lastReadSeq = const {},
  Map<String, String> liveSessionIds = const {},
  OrchestratorStallAlert? stallAlert,
  OrchestratorCoordinatorBlock? coordinatorBlock,
}) {
  final folder = OrchestratorEventFolder()..applyAll(events);
  return folder.project(
    probeMember: probeMember,
    lastReadSeq: lastReadSeq,
    liveSessionIds: liveSessionIds,
    stallAlert: stallAlert,
    coordinatorBlock: coordinatorBlock,
  );
}

/// Persistence backend for append-only orchestrator `.board.jsonl` logs and
/// internal worker session exclusion ids.
abstract interface class OrchestratorBoardStorage {
  String? pathForKey(String key);
  Future<bool> exists(String key);
  Future<List<String>> readLines(String key);
  Future<void> appendLine(String key, String line);
  Future<String?> readRaw(String filename);
  Future<void> writeRaw(String filename, String contents);
}

/// In-memory [OrchestratorBoardStorage] used on web and in `FLUTTER_TEST`.
class MemoryOrchestratorBoardStorage implements OrchestratorBoardStorage {
  final Map<String, List<String>> _boards = {};
  final Map<String, String> _rawFiles = {};

  @override
  String? pathForKey(String key) => null;

  @override
  Future<bool> exists(String key) async => _boards[key]?.isNotEmpty ?? false;

  @override
  Future<List<String>> readLines(String key) async =>
      List<String>.of(_boards[key] ?? const []);

  @override
  Future<void> appendLine(String key, String line) async {
    (_boards[key] ??= []).add(line.replaceAll('\r', '').replaceAll('\n', ''));
  }

  @override
  Future<String?> readRaw(String filename) async => _rawFiles[filename];

  @override
  Future<void> writeRaw(String filename, String contents) async {
    _rawFiles[filename] = contents;
  }

  void clear() {
    _boards.clear();
    _rawFiles.clear();
  }
}

/// Process-wide store managing append-only `<key>.board.jsonl` event logs and
/// persisted worker session ids (for sidebar exclusion across restarts).
class OrchestratorBoardStore {
  OrchestratorBoardStore({OrchestratorBoardStorage? storage})
    : _storage = storage ?? storage_impl.createOrchestratorBoardStorage();

  static final OrchestratorBoardStore instance = OrchestratorBoardStore();

  static const String _workerIdsFile = '_worker_ids.json';
  static const int _maxWorkerIds = 2000;

  final OrchestratorBoardStorage _storage;
  final Map<String, Future<void>> _keyQueues = {};
  final Map<String, int> _headSeqCache = {};
  Set<String>? _cachedWorkerIds;
  Future<Set<String>>? _workerIdsLoadFuture;

  /// On-disk path for [key]'s `.board.jsonl` log, or `null` when in memory.
  String? boardPathFor(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return null;
    return _storage.pathForKey(trimmed);
  }

  Future<bool> exists(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<bool>.value(false);
    return _storage.exists(trimmed);
  }

  Future<T> _serialize<T>(String key, Future<T> Function() action) {
    final previous = _keyQueues[key] ?? Future<void>.value();
    final completer = Completer<void>();
    final next = previous
        .catchError((_) {})
        .whenComplete(() => completer.future);
    _keyQueues[key] = next;

    return previous.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
        if (identical(_keyQueues[key], next)) {
          _keyQueues.remove(key);
        }
      }
    });
  }

  /// Reads and decodes all valid events from `<key>.board.jsonl`.
  Future<List<OrchestratorEvent>> readEvents(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<List<OrchestratorEvent>>.value(const []);
    return _serialize(trimmed, () async {
      final lines = await _storage.readLines(trimmed);
      final events = <OrchestratorEvent>[];
      var maxSeq = 0;
      for (final line in lines) {
        final parsed = OrchestratorEvent.tryParseJsonLine(line);
        if (parsed != null) {
          events.add(parsed);
          if (parsed.seq > maxSeq) maxSeq = parsed.seq;
        }
      }
      _headSeqCache[trimmed] = maxSeq;
      return events;
    });
  }

  /// Atomically allocates the next monotonic `seq` for [key], constructs the
  /// event via [builder], and appends it to `<key>.board.jsonl`.
  Future<OrchestratorEvent> appendEvent(
    String key,
    OrchestratorEvent Function(int nextSeq) builder,
  ) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(key, 'key', 'Board key must not be empty');
    }
    return _serialize(trimmed, () async {
      var head = _headSeqCache[trimmed];
      if (head == null) {
        final lines = await _storage.readLines(trimmed);
        var maxSeq = 0;
        for (final line in lines) {
          final parsed = OrchestratorEvent.tryParseJsonLine(line);
          if (parsed != null && parsed.seq > maxSeq) maxSeq = parsed.seq;
        }
        head = maxSeq;
      }
      final nextSeq = head + 1;
      final event = builder(nextSeq);
      await _storage.appendLine(trimmed, event.toJsonLine());
      _headSeqCache[trimmed] = math.max(nextSeq, event.seq);
      return event;
    });
  }

  /// Appends an already-built [event] to `<key>.board.jsonl` (used when
  /// migrating buffered pre-session events to a newly bound session key).
  Future<void> appendRawEvent(String key, OrchestratorEvent event) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _serialize(trimmed, () async {
      await _storage.appendLine(trimmed, event.toJsonLine());
      final current = _headSeqCache[trimmed] ?? 0;
      if (event.seq > current) _headSeqCache[trimmed] = event.seq;
    });
  }

  Future<Set<String>> _ensureWorkerIdsLoaded() {
    if (_cachedWorkerIds case final cached?) {
      return Future<Set<String>>.value(cached);
    }
    final inFlight = _workerIdsLoadFuture;
    if (inFlight != null) return inFlight;
    late final Future<Set<String>> load;
    load = _loadWorkerIdsFromStorage().whenComplete(() {
      if (identical(_workerIdsLoadFuture, load)) {
        _workerIdsLoadFuture = null;
      }
    });
    _workerIdsLoadFuture = load;
    return load;
  }

  Future<Set<String>> _loadWorkerIdsFromStorage() async {
    final raw = await _storage.readRaw(_workerIdsFile);
    final ids = <String>{};
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['ids'] is List) {
          for (final item in decoded['ids'] as List) {
            if (item is String && item.trim().isNotEmpty) {
              ids.add(item.trim());
            }
          }
        }
      } on Object catch (error) {
        debugPrint('Failed to decode orchestrator worker ids: $error');
      }
    }
    final existing = _cachedWorkerIds;
    if (existing != null) {
      existing.addAll(ids);
      return existing;
    }
    _cachedWorkerIds = ids;
    return ids;
  }

  /// Loads persisted internal orchestrator worker session ids so the sidebar
  /// excludes them unconditionally across restarts.
  Future<Set<String>> loadWorkerIds() async {
    final ids = await _ensureWorkerIdsLoaded();
    return Set<String>.of(ids);
  }

  /// Records [sessionId] into the persisted sidebar exclusion set.
  Future<void> recordWorkerId(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _serialize(_workerIdsFile, () async {
      final ids = await _ensureWorkerIdsLoaded();
      if (!ids.add(trimmed)) return;
      while (ids.length > _maxWorkerIds) {
        ids.remove(ids.first);
      }
      await _storage.writeRaw(
        _workerIdsFile,
        jsonEncode({'version': 1, 'ids': ids.toList()}),
      );
    });
  }

  /// Removes [sessionId] from the persisted sidebar exclusion set.
  Future<void> removeWorkerId(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    return _serialize(_workerIdsFile, () async {
      final ids = await _ensureWorkerIdsLoaded();
      if (!ids.remove(trimmed)) return;
      await _storage.writeRaw(
        _workerIdsFile,
        jsonEncode({'version': 1, 'ids': ids.toList()}),
      );
    });
  }

  static String _modeFile(String key) => '$key.board.mode.json';
  static String _implicitFile(String key) => '$key.board.implicit.json';

  /// Reads whether [key]'s board was activated implicitly by plain-mode
  /// `session_new` (separate from `.board.mode.json` so user mode preferences
  /// like `plan`/`ask`/`agent` are never overwritten).
  Future<bool> readImplicitBoard(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<bool>.value(false);
    final fileName = _implicitFile(trimmed);
    return _serialize(fileName, () async {
      final raw = await _storage.readRaw(fileName);
      if (raw == null || raw.trim().isEmpty) return false;
      try {
        final decoded = jsonDecode(raw);
        return decoded is Map && decoded['implicit'] == true;
      } on Object {
        return false;
      }
    });
  }

  /// Persists whether [key]'s board was activated implicitly.
  Future<void> writeImplicitBoard(String key, bool implicit) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    final fileName = _implicitFile(trimmed);
    return _serialize(fileName, () async {
      await _storage.writeRaw(
        fileName,
        jsonEncode({'version': 1, 'implicit': implicit}),
      );
    });
  }

  /// Loads the persisted unified session mode (`agent`, `ask`, `plan`, or
  /// [orchestratorModeId]) for [key], or `null` when no explicit choice has
  /// been stored yet (legacy boards).
  ///
  /// Backward-compatible with legacy `{ "enabled": bool }` files.
  Future<String?> readSessionMode(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<String?>.value(null);
    final fileName = _modeFile(trimmed);
    return _serialize(fileName, () async {
      final raw = await _storage.readRaw(fileName);
      if (raw == null || raw.trim().isEmpty) return null;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final mode = decoded['mode'];
          if (mode is String && mode.trim().isNotEmpty) {
            return mode.trim();
          }
          final enabled = decoded['enabled'];
          if (enabled is bool) {
            return enabled ? orchestratorModeId : 'agent';
          }
        }
        return null;
      } on Object catch (error) {
        debugPrint('Failed to decode orchestrator mode state: $error');
        return null;
      }
    });
  }

  /// Persists the unified session mode (`agent`, `ask`, `plan`, or
  /// [orchestratorModeId]) for [key].
  Future<void> writeSessionMode(String key, String mode) {
    final trimmed = key.trim();
    final trimmedMode = mode.trim();
    if (trimmed.isEmpty || trimmedMode.isEmpty) return Future<void>.value();
    final fileName = _modeFile(trimmed);
    return _serialize(fileName, () async {
      await _storage.writeRaw(
        fileName,
        jsonEncode({
          'version': 1,
          'mode': trimmedMode,
          'enabled': trimmedMode == orchestratorModeId,
        }),
      );
    });
  }

  static String _readCursorsFile(String key) => '$key.board.reads.json';

  /// Loads persisted participant read cursors (`name -> lastReadSeq`) for
  /// [key] so unread counts survive app restarts without polluting the event
  /// log sequence numbers.
  Future<Map<String, int>> readReadCursors(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<Map<String, int>>.value(const {});
    final fileName = _readCursorsFile(trimmed);
    return _serialize(fileName, () async {
      final raw = await _storage.readRaw(fileName);
      if (raw == null || raw.trim().isEmpty) return const <String, int>{};
      try {
        final decoded = jsonDecode(raw);
        final cursorsRaw = decoded is Map ? decoded['cursors'] : null;
        if (cursorsRaw is! Map) return const <String, int>{};
        final result = <String, int>{};
        for (final entry in cursorsRaw.entries) {
          final k = entry.key;
          final v = entry.value;
          if (k is String && k.trim().isNotEmpty && v is num && v.toInt() > 0) {
            result[k.trim()] = v.toInt();
          }
        }
        return result;
      } on Object catch (error) {
        debugPrint('Failed to decode orchestrator read cursors: $error');
        return const <String, int>{};
      }
    });
  }

  /// Persists participant read cursors (`name -> lastReadSeq`) for [key].
  Future<void> writeReadCursors(String key, Map<String, int> cursors) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    final fileName = _readCursorsFile(trimmed);
    final copy = <String, int>{
      for (final entry in cursors.entries)
        if (entry.key.trim().isNotEmpty && entry.value > 0)
          entry.key.trim(): entry.value,
    };
    return _serialize(fileName, () async {
      await _storage.writeRaw(
        fileName,
        jsonEncode({'version': 1, 'cursors': copy}),
      );
    });
  }

  @visibleForTesting
  void clearCache() {
    _headSeqCache.clear();
    _cachedWorkerIds = null;
    _workerIdsLoadFuture = null;
  }
}
