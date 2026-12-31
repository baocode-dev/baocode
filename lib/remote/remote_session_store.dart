import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:bao_agent/bao_agent.dart'
    show ParsedSessionTranscript, SessionStore;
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
    super.truncated = false,
    super.truncatedParentUuid,
    super.gitBranch,
  }) : super(cwd: remoteCwd, file: null);

  /// Default tail window requested from `claude/readRaw` when opening a remote
  /// transcript (4 MiB).
  static const defaultMaxBytes = 4 * 1024 * 1024;

  static const _maxSingleLineFallbackBytes = 16 * 1024 * 1024;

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
    ParsedSessionTranscript? parsed;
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
      gitBranch: gitBranch,
    );
    if (parsed != null) {
      store.applyParsed(parsed);
    }
    return store;
  }

  final RemoteClient client;
  final String remoteCwd;

  /// Path to the JSONL file on the remote host when an existing session was
  /// loaded; `null` for brand-new sessions or older servers.
  final String? remoteFile;

  final bool _persist;
  final List<String> _pending = [];
  Future<void>? _draining;
  bool _unsupported = false;

  /// Whether the remote server reported `claude/append` as unsupported
  /// (`methodNotFound`), causing subsequent writes to stay in memory.
  bool get unsupported => _unsupported;

  @override
  void writeLine(String line) {
    if (!_persist || _unsupported) return;
    if (client.peer.isClosed) {
      _pending.clear();
      return;
    }
    _pending.add(line);
    _scheduleDrain();
  }

  void _scheduleDrain() {
    if (_draining != null) return;
    final done = Completer<void>();
    _draining = done.future;
    // Clear `_draining` before completing `done`, and always outside `_drain`
    // itself: if `_drain` ever returns before its first `await`, an inline
    // `finally` would run before `_draining` was assigned and leave a
    // completed future stored forever, making `flush()` spin in the microtask
    // loop.
    unawaited(
      _drain().whenComplete(() {
        if (identical(_draining, done.future)) _draining = null;
        if (_pending.isNotEmpty && !_unsupported && !client.peer.isClosed) {
          _scheduleDrain();
        }
        done.complete();
      }),
    );
  }

  Future<void> _drain() async {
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
  }

  /// Waits until all queued remote JSONL appends have settled.
  Future<void> flush() async {
    while (_draining != null) {
      await _draining;
    }
  }
}

bool _hasNonEolByte(Uint8List bytes, int start, int end) {
  for (var i = start; i < end; i++) {
    final b = bytes[i];
    if (b != 0x0a && b != 0x0d) return true;
  }
  return false;
}

({String text, bool truncated}) _trimOversizedLegacyText(
  String text,
  int maxBytes,
) {
  // Fast O(1) upper bound: every UTF-16 code unit encodes to at most 3 UTF-8
  // bytes (surrogate pairs take 2 code units -> 4 UTF-8 bytes <= 6).
  if (text.length * 3 <= maxBytes) {
    return (text: text, truncated: false);
  }
  final bytes = utf8.encode(text);
  if (bytes.length <= maxBytes) {
    return (text: text, truncated: false);
  }
  final start = bytes.length - maxBytes - 1;
  final int lineStart;
  if (bytes[start] == 0x0a) {
    lineStart = start + 1;
  } else {
    final nl = bytes.indexOf(0x0a, start + 1);
    lineStart = nl < 0 ? bytes.length : nl + 1;
  }
  if (_hasNonEolByte(bytes, lineStart, bytes.length)) {
    return (
      text: utf8.decode(
        Uint8List.sublistView(bytes, lineStart),
        allowMalformed: true,
      ),
      truncated: lineStart > 0,
    );
  }
  // Trailing single line exceeds `maxBytes`: preserve that complete line up to
  // the fallback ceiling rather than dropping the entire session to empty.
  var contentEnd = bytes.length;
  while (contentEnd > 0 &&
      (bytes[contentEnd - 1] == 0x0a || bytes[contentEnd - 1] == 0x0d)) {
    contentEnd--;
  }
  if (contentEnd == 0) return (text: '', truncated: false);
  final lineCap = math.max(
    maxBytes,
    RemoteSessionStore._maxSingleLineFallbackBytes,
  );
  final scanFloor = math.max(0, contentEnd - lineCap - 1);
  int? singleStart;
  for (var i = contentEnd - 1; i >= scanFloor; i--) {
    if (bytes[i] == 0x0a) {
      singleStart = i + 1;
      break;
    }
  }
  if (singleStart == null && scanFloor == 0) {
    singleStart = 0;
  }
  if (singleStart == null || contentEnd - singleStart > lineCap) {
    return (text: '', truncated: true);
  }
  final trailingEol = math.min(bytes.length - contentEnd, 2);
  final end = contentEnd + trailingEol;
  return (
    text: utf8.decode(
      Uint8List.sublistView(bytes, singleStart, end),
      allowMalformed: true,
    ),
    truncated: singleStart > 0,
  );
}

ParsedSessionTranscript _parseRemoteTranscript(
  String rawText, {
  required bool sidechain,
  required int? maxBytes,
  required bool serverTruncated,
}) {
  var text = rawText;
  var truncated = serverTruncated;
  // Defensive fallback for legacy remote servers that ignore `maxBytes` and
  // return the entire transcript: slice to the tail on a UTF-8 `0x0A` byte
  // boundary inside the worker isolate before decoding JSON objects.
  if (!truncated && maxBytes != null && maxBytes > 0) {
    final trimmed = _trimOversizedLegacyText(text, maxBytes);
    text = trimmed.text;
    truncated = trimmed.truncated;
  }
  return SessionStore.parseLines(
    const LineSplitter().convert(text),
    sidechain: sidechain,
    truncated: truncated,
  );
}
