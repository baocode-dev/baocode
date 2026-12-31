import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:bao_remote/client.dart'
    show RemoteClient, RemoteException, RpcError;
import 'package:flutter/foundation.dart' show debugPrint;

/// A [SessionStore] whose JSONL transcript lives on a remote SSH/WSL host
/// instead of the local desktop filesystem.
///
/// Hydrates on [open] via [RemoteClient.claudeReadRaw] (bounded by default to
/// [defaultMaxBytes] so 100+ MB remote sessions never saturate SSH or exhaust
/// desktop memory, and parsed off the UI isolate) without emitting local disk
/// writes (`file` is always `null`), then serializes every appended JSONL line
/// strictly append-only over [RemoteClient.claudeAppend] (`replace: false`) so
/// remote Claude Code, built-in `bao_agent`, and locally executed desktop
/// plugins all share one remote conversation file without ever overwriting or
/// truncating earlier history.
class RemoteSessionStore extends SessionStore {
  RemoteSessionStore._({
    required this.client,
    required this.remoteCwd,
    required super.sessionId,
    required this._persist,
    this.remoteFile,
    this.truncated = false,
    this._truncatedParentUuid,
    Map<String, Map<String, Object?>>? hydratedByUuid,
    super.gitBranch,
  }) : _hydratedByUuid = hydratedByUuid ?? <String, Map<String, Object?>>{},
       super(cwd: remoteCwd, file: null);

  /// Default tail window requested from `claude/readRaw` when opening a remote
  /// transcript (4 MiB).
  static const defaultMaxBytes = 4 * 1024 * 1024;

  static const _maxSingleLineFallbackChars = 16 * 1024 * 1024;

  /// Opens a remote-backed session store for `(remoteCwd, sessionId)` on
  /// [client], hydrating existing JSONL lines via `claude/readRaw`.
  ///
  /// Requests at most the trailing [maxBytes] bytes (default [defaultMaxBytes];
  /// pass `null` to request the full transcript) and parses the returned JSONL
  /// off the UI isolate. Gracefully falls back to an empty in-memory store when
  /// the session does not exist yet, the remote server does not implement
  /// `claude/readRaw`, or the read fails.
  static Future<RemoteSessionStore> open({
    required RemoteClient client,
    required String remoteCwd,
    required String sessionId,
    bool persist = true,
    bool sidechain = false,
    String? gitBranch,
    int? maxBytes = defaultMaxBytes,
  }) async {
    ({String file, String text, bool truncated})? raw;
    try {
      raw = await client.claudeReadRaw(
        remoteCwd,
        sessionId,
        maxBytes: maxBytes,
      );
    } on Object catch (error) {
      debugPrint(
        'Remote session read failed for $sessionId (starting empty): $error',
      );
    }
    _ParsedRemoteTranscript? parsed;
    if (raw != null && raw.text.isNotEmpty) {
      final rawText = raw.text;
      final serverTruncated = raw.truncated;
      parsed = await Isolate.run(
        () => _parseRemoteTranscript(
          rawText,
          sidechain: sidechain,
          maxBytes: maxBytes,
          serverTruncated: serverTruncated,
        ),
      );
    }
    final store = RemoteSessionStore._(
      client: client,
      remoteCwd: remoteCwd,
      sessionId: sessionId,
      persist: persist,
      remoteFile: raw?.file,
      truncated: parsed?.truncated ?? raw?.truncated ?? false,
      truncatedParentUuid: parsed?.truncatedParentUuid,
      hydratedByUuid: parsed?.byUuid,
      gitBranch: gitBranch,
    );
    if (parsed != null) {
      store.extras.addAll(parsed.extras);
      store.chain.addAll(parsed.chain);
    }
    return store;
  }

  final RemoteClient client;
  final String remoteCwd;

  /// Path to the JSONL file on the remote host when an existing session was
  /// loaded; `null` for brand-new sessions or older servers.
  final String? remoteFile;

  /// Whether earlier lines of the remote JSONL transcript were omitted on
  /// [open]. When `true`, in-memory [chain] holds only the active tail; all
  /// remote persistence remains strictly append-only (`replace: false`) so the
  /// remote prefix is never overwritten or lost.
  final bool truncated;

  /// Parent UUID immediately preceding the earliest loaded entry when
  /// [truncated] is `true`, preserved so rewinding to the first loaded entry
  /// still links subsequent appends to the pre-tail ancestor in the remote
  /// JSONL tree instead of writing `parentUuid: null`.
  final String? _truncatedParentUuid;

  final Map<String, Map<String, Object?>> _hydratedByUuid;
  final bool _persist;
  final List<String> _pending = [];
  Future<void>? _draining;
  bool _unsupported = false;

  /// Whether the remote server reported `claude/append` as unsupported
  /// (`methodNotFound`), causing subsequent writes to stay in memory.
  bool get unsupported => _unsupported;

  @override
  String? get leaf => super.leaf ?? _truncatedParentUuid;

  @override
  Map<String, Object?>? operator [](String uuid) =>
      super[uuid] ?? _hydratedByUuid[uuid];

  @override
  bool contains(String uuid) =>
      super.contains(uuid) || _hydratedByUuid.containsKey(uuid);

  @override
  void writeLine(String line) {
    if (!_persist || _unsupported) return;
    _pending.add(line);
    _draining ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_pending.isNotEmpty && !_unsupported) {
        if (client.peer.isClosed) {
          _pending.clear();
          return;
        }
        final batch = List<String>.of(_pending);
        _pending.clear();
        try {
          // Strictly append-only (`replace: false`): never overwrite the remote
          // JSONL file from a potentially tail-truncated in-memory store.
          final ok = await client.claudeAppend(remoteCwd, sessionId, batch);
          if (!ok) {
            _unsupported = true;
            _pending.clear();
            return;
          }
        } on RpcError catch (error) {
          if (error.code == RpcError.methodNotFound) {
            _unsupported = true;
            _pending.clear();
            return;
          }
          debugPrint('Remote session append failed for $sessionId: $error');
        } on RemoteException catch (error) {
          if (error.code == RpcError.methodNotFound) {
            _unsupported = true;
            _pending.clear();
            return;
          }
          debugPrint('Remote session append failed for $sessionId: $error');
        } on Object catch (error) {
          debugPrint('Remote session append failed for $sessionId: $error');
        }
      }
    } finally {
      _draining = null;
      if (_pending.isNotEmpty && !_unsupported && !client.peer.isClosed) {
        _draining = _drain();
      }
    }
  }

  /// Waits until all queued remote JSONL appends have settled.
  Future<void> flush() async {
    while (_draining != null) {
      await _draining;
    }
  }
}

typedef _ParsedRemoteTranscript = ({
  Map<String, Map<String, Object?>> byUuid,
  List<Map<String, Object?>> chain,
  List<Map<String, Object?>> extras,
  bool truncated,
  String? truncatedParentUuid,
});

bool _isKeptRemoteEntry(Map<String, Object?> entry) => switch (entry['type']) {
  'user' || 'assistant' || 'system' || 'attachment' => true,
  _ => false,
};

({String text, bool truncated}) _trimOversizedLegacyText(
  String text,
  int maxChars,
) {
  if (text.length <= maxChars) return (text: text, truncated: false);
  final start = text.length - maxChars - 1;
  final int lineStart;
  if (text.codeUnitAt(start) == 0x0a) {
    lineStart = start + 1;
  } else {
    final nl = text.indexOf('\n', start + 1);
    lineStart = nl < 0 ? text.length : nl + 1;
  }
  var hasContent = false;
  for (var i = lineStart; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit != 0x0a && unit != 0x0d) {
      hasContent = true;
      break;
    }
  }
  if (hasContent) {
    return (text: text.substring(lineStart), truncated: lineStart > 0);
  }
  // Trailing single line exceeds `maxChars`: preserve that complete line up to
  // the fallback ceiling rather than dropping the entire session to empty.
  var contentEnd = text.length;
  while (contentEnd > 0 &&
      (text.codeUnitAt(contentEnd - 1) == 0x0a ||
          text.codeUnitAt(contentEnd - 1) == 0x0d)) {
    contentEnd--;
  }
  if (contentEnd == 0) return (text: '', truncated: false);
  final lineCap = math.max(
    maxChars,
    RemoteSessionStore._maxSingleLineFallbackChars,
  );
  final prevNl = text.lastIndexOf('\n', contentEnd - 1);
  final singleStart = prevNl < 0 ? 0 : prevNl + 1;
  if (contentEnd - singleStart > lineCap) {
    return (text: '', truncated: true);
  }
  final end = math.min(text.length, singleStart + lineCap);
  return (text: text.substring(singleStart, end), truncated: singleStart > 0);
}

_ParsedRemoteTranscript _parseRemoteTranscript(
  String rawText, {
  required bool sidechain,
  required int? maxBytes,
  required bool serverTruncated,
}) {
  var text = rawText;
  var truncated = serverTruncated;
  // Defensive fallback for legacy remote servers that ignore `maxBytes` and
  // return the entire transcript: slice to the tail on a `\n` boundary inside
  // the worker isolate before decoding JSON objects.
  if (!truncated &&
      maxBytes != null &&
      maxBytes > 0 &&
      text.length > maxBytes) {
    final trimmed = _trimOversizedLegacyText(text, maxBytes);
    text = trimmed.text;
    truncated = trimmed.truncated;
  }

  final byUuid = <String, Map<String, Object?>>{};
  final extras = <Map<String, Object?>>[];
  final chain = <Map<String, Object?>>[];
  final entries = <Map<String, Object?>>[];
  for (final line in const LineSplitter().convert(text)) {
    if (line.trim().isEmpty) continue;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map) entries.add(decoded.cast<String, Object?>());
    } on FormatException {
      continue;
    }
  }

  final indexByUuid = <String, int>{};
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    if (entry['uuid'] case final String uuid) {
      byUuid[uuid] = entry;
      indexByUuid[uuid] = i;
    }
    if (!_isKeptRemoteEntry(entry)) extras.add(entry);
  }

  final branch = <Map<String, Object?>>[];
  final seen = <String>{};
  int? previousKept(int before) {
    for (var i = before - 1; i >= 0; i--) {
      final entry = entries[i];
      if (_isKeptRemoteEntry(entry) &&
          (sidechain || entry['isSidechain'] != true)) {
        final uuid = entry['uuid'];
        if (uuid is String && !seen.contains(uuid)) return i;
      }
    }
    return null;
  }

  bool hasEarlierSiblingWithParent(int before, String parentUuid) {
    for (var i = before - 1; i >= 0; i--) {
      final entry = entries[i];
      if (!_isKeptRemoteEntry(entry) ||
          (!sidechain && entry['isSidechain'] == true)) {
        continue;
      }
      final p = (entry['parentUuid'] ?? entry['logicalParentUuid']) as String?;
      if (p == parentUuid) return true;
    }
    return false;
  }

  for (var row = previousKept(entries.length); row != null;) {
    final entry = entries[row];
    final uuid = entry['uuid'] as String;
    if (!seen.add(uuid)) break;
    branch.add(entry);
    final parent =
        (entry['parentUuid'] ?? entry['logicalParentUuid']) as String?;
    if (parent == null) {
      row = null;
    } else if (indexByUuid[parent] case final target?) {
      row = target;
    } else if (truncated && hasEarlierSiblingWithParent(row, parent)) {
      // Truncated rewind branch whose fork point sits before the loaded tail:
      // stop cleanly instead of stitching an abandoned sibling branch.
      row = null;
    } else {
      row = previousKept(row);
    }
  }

  chain.addAll(branch.reversed.where(_isKeptRemoteEntry));
  String? truncatedParentUuid;
  if (truncated && chain.isNotEmpty) {
    final first = chain.first;
    final parent =
        (first['parentUuid'] ?? first['logicalParentUuid']) as String?;
    if (parent != null && parent.isNotEmpty && !byUuid.containsKey(parent)) {
      truncatedParentUuid = parent;
    }
  }
  return (
    byUuid: byUuid,
    chain: chain,
    extras: extras,
    truncated: truncated,
    truncatedParentUuid: truncatedParentUuid,
  );
}
