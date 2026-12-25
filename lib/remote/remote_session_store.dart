import 'dart:async';
import 'dart:convert';

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:bao_remote/client.dart'
    show RemoteClient, RemoteException, RpcError;
import 'package:flutter/foundation.dart' show debugPrint;

/// A [SessionStore] whose JSONL transcript lives on a remote SSH/WSL host
/// instead of the local desktop filesystem.
///
/// Hydrates on [open] via [RemoteClient.claudeReadRaw] without emitting local
/// disk writes (`file` is always `null`), then serializes every appended JSONL
/// line over [RemoteClient.claudeAppend] so remote Claude Code, built-in
/// `bao_agent`, and locally executed desktop plugins all share one remote
/// conversation file.
class RemoteSessionStore extends SessionStore {
  RemoteSessionStore._({
    required this.client,
    required this.remoteCwd,
    required super.sessionId,
    required this._persist,
    this.remoteFile,
    super.gitBranch,
  }) : super(cwd: remoteCwd, file: null);

  /// Opens a remote-backed session store for `(remoteCwd, sessionId)` on
  /// [client], hydrating any existing JSONL lines via `claude/readRaw`.
  ///
  /// Gracefully falls back to an empty in-memory store when the session does
  /// not exist yet, the remote server does not implement `claude/readRaw`, or
  /// the read fails.
  static Future<RemoteSessionStore> open({
    required RemoteClient client,
    required String remoteCwd,
    required String sessionId,
    bool persist = true,
    bool sidechain = false,
    String? gitBranch,
  }) async {
    ({String file, String text})? raw;
    try {
      raw = await client.claudeReadRaw(remoteCwd, sessionId);
    } on Object catch (error) {
      debugPrint(
        'Remote session read failed for $sessionId (starting empty): $error',
      );
    }
    final store = RemoteSessionStore._(
      client: client,
      remoteCwd: remoteCwd,
      sessionId: sessionId,
      persist: persist,
      remoteFile: raw?.file,
      gitBranch: gitBranch,
    );
    if (raw != null && raw.text.isNotEmpty) {
      store.loadLines(
        const LineSplitter().convert(raw.text),
        sidechain: sidechain,
      );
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
