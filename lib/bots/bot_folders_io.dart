import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import 'bot_folders.dart';

class DataBotFolders implements BotFolders {
  static const _deletingPrefix = '.deleting-';
  static final _deleting = <String>{};
  static final _pendingDeletes = <Future<void>>{};
  static int _nonce = 0;

  @visibleForTesting
  static Future<void> drainPendingDeletes() async {
    while (_pendingDeletes.isNotEmpty) {
      await Future.wait(_pendingDeletes.toList());
    }
  }

  static void _deleteAsync(String path) {
    if (!_deleting.add(path)) return;
    late final Future<void> task;
    task = Directory(path)
        .delete(recursive: true)
        .then<void>((_) {}, onError: (_) {})
        .whenComplete(() {
          _deleting.remove(path);
          _pendingDeletes.remove(task);
        });
    _pendingDeletes.add(task);
    unawaited(task);
  }

  @override
  String? get root => DataDirectory.current.botsDir;

  @override
  List<String> folders() {
    final root = this.root;
    if (root == null) return const [];
    try {
      final result = <String>[];
      for (final entry in Directory(root).listSync()) {
        if (entry is! Directory) continue;
        if (p.basename(entry.path).startsWith(_deletingPrefix)) {
          _deleteAsync(entry.path);
          continue;
        }
        result.add(entry.path);
      }
      return result..sort();
    } on FileSystemException {
      return const [];
    }
  }

  @override
  void make(String folder) {
    try {
      Directory(folder).createSync(recursive: true);
    } on FileSystemException {
      // Its agent says so, when it cannot start there.
    }
  }

  @override
  void delete(String folder) {
    final normalized = p.normalize(folder);
    final parent = p.dirname(normalized);
    final dir = Directory(normalized);
    if (parent != normalized) {
      final tomb = p.join(
        parent,
        '$_deletingPrefix${DateTime.now().microsecondsSinceEpoch}-${++_nonce}',
      );
      try {
        dir.renameSync(tomb);
        _deleteAsync(tomb);
        return;
      } on FileSystemException {
        // Gone already, or cannot rename (e.g. locked on Windows): fall back
        // to asynchronous recursive removal if still present.
      }
    }
    try {
      if (!dir.existsSync()) return;
    } on FileSystemException {
      return;
    }
    _deleteAsync(normalized);
  }

  @override
  List<String> filesIn(String folder) {
    try {
      return [
        for (final entry in Directory(folder).listSync())
          if (entry is File) entry.path,
      ]..sort();
    } on FileSystemException {
      return const [];
    }
  }

  @override
  Uint8List? readFile(String path) {
    try {
      return File(path).readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }

  @override
  void writeFile(String path, Uint8List bytes) {
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);
    } on FileSystemException {
      // Left as it was.
    }
  }

  @override
  void deleteFile(String path) {
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // Gone already.
    }
  }
}
