import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../chat/composer/composer_files.dart';
import 'data_dir.dart';
import 'uuremote_paste.dart' show PasteboardState, PasteboardStateReader;

/// Resolves macOS UU Remote lazy-transfer clipboard sentinels
/// (`.../com.netease.uuremote.server/Clipboard/.uuremote_*`, 0 bytes) into the
/// real files they represent.
///
/// When a file (including a right-click-copied image from WeChat on Windows)
/// is synced across UU Remote to macOS, `com.netease.uuremote.server` places a
/// 0-byte hidden sentinel file on `NSPasteboard` and watches FSEvents for that
/// sentinel to be copied into another directory, where it replaces the sentinel
/// with the real transferred file(s) and clears `NSPasteboard.general`.
Future<List<ComposerFile>> resolveUuRemotePasteFiles(
  List<ComposerFile> files, {
  PasteboardStateReader? readPasteboardState,
}) => UuRemotePasteResolver.instance.resolve(
  files,
  readPasteboardState: readPasteboardState,
);

/// Returns the last materialized UU Remote paste files when `UURemoteServer`
/// cleared `NSPasteboard.general` after the first paste and nothing new has
/// been copied since.
Future<List<ComposerFile>> uuRemoteClearedPasteFallback({
  PasteboardStateReader? readPasteboardState,
}) => UuRemotePasteResolver.instance.fallbackIfCleared(
  readPasteboardState: readPasteboardState,
);

/// Materializes macOS UU Remote 0-byte clipboard sentinel files into real
/// cached files so any paste target (composer, stash, markdown, explorer)
/// receives the actual image or file instead of `.uuremote_*`.
class UuRemotePasteResolver {
  UuRemotePasteResolver({
    String? Function()? stagingParent,
    String? Function()? cacheRoot,
    this.readPasteboardState,
    this.pollInterval = const Duration(milliseconds: 50),
    this.initialTimeout = const Duration(seconds: 6),
    this.transferTimeout = const Duration(seconds: 30),
    this.settleDuration = const Duration(milliseconds: 180),
    this.zeroByteSettleDuration = const Duration(milliseconds: 600),
    this.pendingClearWindow = const Duration(seconds: 5),
    this.cacheTtl = const Duration(days: 7),
    this.orphanStagingAge = const Duration(minutes: 10),
    DateTime Function()? now,
  }) : _stagingParent = stagingParent ?? _defaultStagingParent,
       _cacheRoot = cacheRoot ?? _defaultCacheRoot,
       _now = now ?? DateTime.now;

  static final UuRemotePasteResolver instance = UuRemotePasteResolver();

  static const _maxCacheEntries = 16;
  static const _maxSnapshotEntries = 500;
  static const _sentinelPrefix = '.uuremote_';
  static const _stagingPrefix = 'baocode-uuremote-';

  final String? Function() _stagingParent;
  final String? Function() _cacheRoot;
  final PasteboardStateReader? readPasteboardState;
  final Duration pollInterval;
  final Duration initialTimeout;
  final Duration transferTimeout;
  final Duration settleDuration;
  final Duration zeroByteSettleDuration;
  final Duration pendingClearWindow;
  final Duration cacheTtl;
  final Duration orphanStagingAge;
  final DateTime Function() _now;

  final Map<String, _CacheEntry> _cache = {};
  final Map<String, Future<List<ComposerFile>>> _inFlight = {};
  final Set<String> _activeStagingDirs = {};
  _ClearedFallback? _clearedFallback;
  var _nextNonce = 0;

  static String? _defaultStagingParent() => Platform.environment['HOME'];

  static String _defaultCacheRoot() =>
      p.join(DataDirectory.current.cacheDir, 'uuremote-paste');

  /// Whether [path] matches UU Remote's macOS clipboard sentinel layout:
  /// `.../*uuremote*/Clipboard/.uuremote_*`.
  static bool isSentinelPath(String path) {
    final parts = path
        .split(RegExp(r'[/\\]+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.length < 3) return false;
    final name = parts.last;
    if (!name.startsWith(_sentinelPrefix)) return false;
    final parent = parts[parts.length - 2];
    if (parent.toLowerCase() != 'clipboard') return false;
    final grandparent = parts[parts.length - 3].toLowerCase();
    return grandparent.contains('uuremote');
  }

  /// Replaces any 0-byte UU Remote sentinel files in [files] with their
  /// materialized real files. Non-sentinel entries are returned as-is; expired
  /// or timed-out sentinels are dropped rather than pasted as broken chips.
  Future<List<ComposerFile>> resolve(
    List<ComposerFile> files, {
    PasteboardStateReader? readPasteboardState,
  }) async {
    if (!files.any((f) => !f.directory && isSentinelPath(f.path))) {
      if (files.isNotEmpty) _clearedFallback = null;
      return files;
    }
    final stateReader = readPasteboardState ?? this.readPasteboardState;
    final preState = stateReader != null ? await stateReader() : null;

    final resolved = <ComposerFile>[];
    var materializedAny = false;
    for (final file in files) {
      if (file.directory || !isSentinelPath(file.path)) {
        resolved.add(file);
        continue;
      }
      final outcome = await _resolveOne(file);
      if (outcome.files.isNotEmpty) {
        resolved.addAll(outcome.files);
        if (outcome.materialized) materializedAny = true;
      }
    }

    if (materializedAny && stateReader != null) {
      final postState = await stateReader();
      _recordClearedFallback(preState, postState, resolved);
    } else if (!materializedAny) {
      _clearedFallback = null;
    }
    return resolved;
  }

  /// Returns the last materialized files if `UURemoteServer` cleared
  /// `NSPasteboard.general` after materializing a sentinel and the user has
  /// not copied anything else since.
  Future<List<ComposerFile>> fallbackIfCleared({
    PasteboardStateReader? readPasteboardState,
  }) async {
    final fallback = _clearedFallback;
    if (fallback == null) return const [];
    final stateReader = readPasteboardState ?? this.readPasteboardState;
    if (stateReader == null) return const [];
    final state = await stateReader();
    if (state == null) return const [];

    if (!state.isEmpty) {
      if (fallback.pinnedChangeCount != null ||
          state.changeCount != fallback.pendingFromChangeCount) {
        _clearedFallback = null;
      }
      return const [];
    }

    if (!await _allExist(fallback.files)) {
      _clearedFallback = null;
      return const [];
    }

    if (fallback.pinnedChangeCount case final pinned?) {
      if (state.changeCount == pinned) return fallback.files;
      _clearedFallback = null;
      return const [];
    }

    final from = fallback.pendingFromChangeCount;
    final expiresAt = fallback.expiresAt;
    if (from != null &&
        expiresAt != null &&
        state.changeCount > from &&
        !_now().isAfter(expiresAt)) {
      _clearedFallback = _ClearedFallback.pinned(
        changeCount: state.changeCount,
        files: fallback.files,
      );
      return fallback.files;
    }

    _clearedFallback = null;
    return const [];
  }

  void _recordClearedFallback(
    PasteboardState? preState,
    PasteboardState? postState,
    List<ComposerFile> resolved,
  ) {
    if (postState == null) return;
    if (postState.isEmpty) {
      _clearedFallback = _ClearedFallback.pinned(
        changeCount: postState.changeCount,
        files: List.unmodifiable(resolved),
      );
      return;
    }
    if (preState != null && postState.changeCount == preState.changeCount) {
      _clearedFallback = _ClearedFallback.pending(
        fromChangeCount: preState.changeCount,
        expiresAt: _now().add(pendingClearWindow),
        files: List.unmodifiable(resolved),
      );
      return;
    }
    // Something else was copied to the pasteboard during materialization.
    _clearedFallback = null;
  }

  Future<({List<ComposerFile> files, bool materialized})> _resolveOne(
    ComposerFile file,
  ) async {
    final stat = await FileStat.stat(file.path);
    if (stat.type == FileSystemEntityType.notFound) {
      // Dead sentinel: drop instead of inserting a broken path.
      return (files: const <ComposerFile>[], materialized: false);
    }
    if (stat.type != FileSystemEntityType.file || stat.size > 0) {
      // Not a 0-byte placeholder; keep untouched.
      return (files: [file], materialized: false);
    }

    final cached = _cache[file.path];
    if (cached != null &&
        cached.sentinelModified == stat.modified &&
        await _allExist(cached.files)) {
      return (files: cached.files, materialized: true);
    }

    final existing = _inFlight[file.path];
    if (existing != null) {
      final files = await existing;
      return (files: files, materialized: files.isNotEmpty);
    }

    final future = _materialize(file.path, stat.modified);
    _inFlight[file.path] = future;
    try {
      final files = await future;
      return (files: files, materialized: files.isNotEmpty);
    } finally {
      if (identical(_inFlight[file.path], future)) {
        _inFlight.remove(file.path);
      }
    }
  }

  Future<List<ComposerFile>> _materialize(
    String sentinelPath,
    DateTime sentinelModified,
  ) async {
    final stagingBase = _stagingParent();
    if (stagingBase == null || stagingBase.isEmpty) return const [];
    final stagingParentDir = Directory(stagingBase);
    if (!await stagingParentDir.exists()) return const [];
    final cacheBase =
        _cacheRoot() ??
        p.join(Directory.systemTemp.path, 'baocode-uuremote-paste');

    final nonce = '${_now().microsecondsSinceEpoch}-${_nextNonce++}';
    final sentinelName = p.basename(sentinelPath);
    Directory? stagingDir;
    Directory? destDir;
    Future<void>? orphanCleanup;
    var movedAll = false;

    try {
      stagingDir = await stagingParentDir.createTemp(_stagingPrefix);
      _activeStagingDirs.add(stagingDir.path);
      orphanCleanup = _pruneOrphanStaging(stagingParentDir);
      await File(sentinelPath).copy(p.join(stagingDir.path, sentinelName));

      final ready = await _waitForMaterializedEntries(stagingDir, sentinelName);
      if (ready.isEmpty) return const [];

      destDir = Directory(p.join(cacheBase, nonce));
      await destDir.create(recursive: true);

      final result = <ComposerFile>[];
      for (final entry in ready) {
        final name = p.basename(entry.path);
        final target = p.join(destDir.path, name);
        final isDir = await _moveEntity(entry, target);
        result.add(ComposerFile(target, directory: isDir));
      }
      movedAll = true;

      if (result.isNotEmpty) {
        _remember(sentinelPath, sentinelModified, result);
        await _pruneOldCache(cacheBase);
      }
      return result;
    } on Object {
      if (!movedAll && destDir != null) {
        try {
          if (await FileSystemEntity.type(destDir.path, followLinks: false) ==
              FileSystemEntityType.directory) {
            await destDir.delete(recursive: true);
          }
        } on Object {
          // Best-effort cleanup.
        }
      }
      return const [];
    } finally {
      if (orphanCleanup != null) {
        await orphanCleanup;
      }
      if (stagingDir != null) {
        _activeStagingDirs.remove(stagingDir.path);
        try {
          if (await FileSystemEntity.type(
                stagingDir.path,
                followLinks: false,
              ) ==
              FileSystemEntityType.directory) {
            await stagingDir.delete(recursive: true);
          }
        } on Object {
          // Best-effort cleanup.
        }
      }
    }
  }

  Future<List<FileSystemEntity>> _waitForMaterializedEntries(
    Directory stagingDir,
    String sentinelName,
  ) async {
    final start = _now();
    var transferStarted = false;
    String? lastSignature;
    DateTime? stableSince;

    while (true) {
      final now = _now();
      final deadline = start.add(
        transferStarted ? transferTimeout : initialTimeout,
      );

      final entries = <FileSystemEntity>[];
      try {
        await for (final entity in stagingDir.list(followLinks: false)) {
          final name = p.basename(entity.path);
          if (name == '.DS_Store') continue;
          entries.add(entity);
        }
      } on FileSystemException {
        return const [];
      }

      var sentinelPresent = false;
      final realEntries = <FileSystemEntity>[];
      for (final entry in entries) {
        final name = p.basename(entry.path);
        if (name == sentinelName || name.startsWith(_sentinelPrefix)) {
          sentinelPresent = true;
        } else {
          realEntries.add(entry);
        }
      }
      realEntries.sort((a, b) => a.path.compareTo(b.path));

      if (!sentinelPresent) {
        transferStarted = true;
      }

      if (!sentinelPresent && realEntries.isNotEmpty) {
        final snapshot = await _snapshot(realEntries);
        if (snapshot.signature == lastSignature) {
          stableSince ??= now;
          final requiredSettle = snapshot.hasContent
              ? settleDuration
              : zeroByteSettleDuration;
          if (now.difference(stableSince) >= requiredSettle) {
            return realEntries;
          }
        } else {
          lastSignature = snapshot.signature;
          stableSince = now;
        }
      } else {
        lastSignature = null;
        stableSince = null;
      }

      if (!now.isBefore(deadline)) {
        return const [];
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  Future<({String signature, bool hasContent})> _snapshot(
    List<FileSystemEntity> entries,
  ) async {
    final buffer = StringBuffer();
    var hasContent = false;
    var count = 0;

    Future<void> visit(FileSystemEntity entity) async {
      if (count >= _maxSnapshotEntries) return;
      count++;
      final stat = await FileStat.stat(entity.path);
      if (stat.type == FileSystemEntityType.file && stat.size > 0) {
        hasContent = true;
      } else if (stat.type == FileSystemEntityType.link) {
        hasContent = true;
      }
      buffer
        ..write(entity.path)
        ..write('|')
        ..write(stat.type)
        ..write('|')
        ..write(stat.size)
        ..write('|')
        ..write(stat.modified.microsecondsSinceEpoch)
        ..write('\n');

      if (entity is Directory && count < _maxSnapshotEntries) {
        final children = <FileSystemEntity>[];
        try {
          await for (final child in entity.list(followLinks: false)) {
            children.add(child);
          }
        } on FileSystemException {
          return;
        }
        children.sort((a, b) => a.path.compareTo(b.path));
        for (final child in children) {
          await visit(child);
        }
      }
    }

    for (final entry in entries) {
      await visit(entry);
    }
    return (signature: buffer.toString(), hasContent: hasContent);
  }

  Future<bool> _moveEntity(FileSystemEntity entity, String target) async {
    final isDir = entity is Directory;
    try {
      await entity.rename(target);
      return isDir;
    } on FileSystemException {
      // Cross-device rename fallback (e.g. BAOCODE_DATA_DIR on another volume).
      await _copyRecursive(entity, target);
      return isDir;
    }
  }

  Future<void> _copyRecursive(FileSystemEntity entity, String target) async {
    if (entity is File) {
      await entity.copy(target);
      return;
    }
    if (entity is Link) {
      await Link(target).create(await entity.target());
      return;
    }
    if (entity is Directory) {
      await Directory(target).create(recursive: true);
      await for (final child in entity.list(followLinks: false)) {
        await _copyRecursive(child, p.join(target, p.basename(child.path)));
      }
    }
  }

  void _remember(
    String sentinelPath,
    DateTime sentinelModified,
    List<ComposerFile> files,
  ) {
    _cache.remove(sentinelPath);
    _cache[sentinelPath] = _CacheEntry(
      sentinelModified: sentinelModified,
      files: List.unmodifiable(files),
    );
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<bool> _allExist(List<ComposerFile> files) async {
    for (final file in files) {
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return false;
      }
    }
    return true;
  }

  Future<void> _pruneOrphanStaging(Directory stagingParentDir) async {
    final cutoff = _now().subtract(orphanStagingAge);
    try {
      await for (final entity in stagingParentDir.list(followLinks: false)) {
        if (entity is! Directory) continue;
        if (!p.basename(entity.path).startsWith(_stagingPrefix)) continue;
        if (_activeStagingDirs.contains(entity.path)) continue;
        if (await FileSystemEntity.type(entity.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete(recursive: true);
        }
      }
    } on Object {
      // Best-effort cleanup.
    }
  }

  Future<void> _pruneOldCache(String cacheBase) async {
    final cutoff = _now().subtract(cacheTtl);
    final protectedDirs = <String>{
      for (final entry in _cache.values)
        for (final file in entry.files) p.dirname(file.path),
      if (_clearedFallback case final fallback?)
        for (final file in fallback.files) p.dirname(file.path),
    };
    try {
      final root = Directory(cacheBase);
      if (!await root.exists()) return;
      await for (final child in root.list(followLinks: false)) {
        if (protectedDirs.contains(child.path)) continue;
        if (await FileSystemEntity.type(child.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        final stat = await child.stat();
        if (stat.modified.isBefore(cutoff)) {
          await child.delete(recursive: true);
        }
      }
    } on Object {
      // Best-effort cleanup.
    }
  }
}

class _CacheEntry {
  _CacheEntry({required this.sentinelModified, required this.files});

  final DateTime sentinelModified;
  final List<ComposerFile> files;
}

class _ClearedFallback {
  _ClearedFallback.pinned({required int changeCount, required this.files})
    : pinnedChangeCount = changeCount,
      pendingFromChangeCount = null,
      expiresAt = null;

  _ClearedFallback.pending({
    required int fromChangeCount,
    required this.expiresAt,
    required this.files,
  }) : pinnedChangeCount = null,
       pendingFromChangeCount = fromChangeCount;

  final int? pinnedChangeCount;
  final int? pendingFromChangeCount;
  final DateTime? expiresAt;
  final List<ComposerFile> files;
}
