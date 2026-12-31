import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:bao_agent/encoding.dart';

import 'todo_local.dart';
import 'todo_tag.dart';

/// First bytes inspected for NUL to skip binary files, matching `local_search`.
const _headBytes = 64 * 1024;

Future<Map<String, TodoLocalVerifyResult>?> verifyLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) {
  if (paths.isEmpty) return Future.value(const {});
  final copyPaths = List<String>.unmodifiable(paths);
  final copyTags = List<String>.unmodifiable(tags);
  return Isolate.run(
    () => _verifyBatchSync(
      copyPaths,
      copyTags,
      maxMatchesPerFile: maxMatchesPerFile,
      maxBytes: maxBytes,
      requireBlockDelimiter: true,
    ),
  );
}

Future<Map<String, TodoLocalVerifyResult>?> scanLocalTodoFiles(
  List<String> paths, {
  required List<String> tags,
  required int maxMatchesPerFile,
  required int maxBytes,
}) {
  if (paths.isEmpty) return Future.value(const {});
  final copyPaths = List<String>.unmodifiable(paths);
  final copyTags = List<String>.unmodifiable(tags);
  return Isolate.run(
    () => _verifyBatchSync(
      copyPaths,
      copyTags,
      maxMatchesPerFile: maxMatchesPerFile,
      maxBytes: maxBytes,
      requireBlockDelimiter: false,
    ),
  );
}

Future<TodoLocalVerifyResult?> scanLocalTodoFile(
  String path, {
  required List<String> tags,
  required int maxMatches,
  required int maxBytes,
}) {
  final copyTags = List<String>.unmodifiable(tags);
  return Isolate.run(() {
    final map = _verifyBatchSync(
      [path],
      copyTags,
      maxMatchesPerFile: maxMatches,
      maxBytes: maxBytes,
      requireBlockDelimiter: false,
    );
    return map[path] ?? const TodoLocalVerifyResult.missing();
  });
}

Future<({bool exists, List<TodoDirEntry> entries})?> listLocalTodoDirectory(
  String directory,
) async {
  try {
    final dir = Directory(directory);
    if (!await dir.exists()) {
      return (exists: false, entries: const <TodoDirEntry>[]);
    }
    final entries = <TodoDirEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is Directory) {
        entries.add(TodoDirEntry(path: entity.path, isDirectory: true));
      } else if (entity is File) {
        entries.add(TodoDirEntry(path: entity.path, isDirectory: false));
      } else if (entity is Link) {
        final type = await FileSystemEntity.type(entity.path);
        if (type == FileSystemEntityType.directory) {
          entries.add(TodoDirEntry(path: entity.path, isDirectory: true));
        } else if (type == FileSystemEntityType.file) {
          entries.add(TodoDirEntry(path: entity.path, isDirectory: false));
        }
      }
    }
    return (exists: true, entries: entries);
  } on FileSystemException {
    return null;
  }
}

Map<String, TodoLocalVerifyResult> _verifyBatchSync(
  List<String> paths,
  List<String> tags, {
  required int maxMatchesPerFile,
  required int maxBytes,
  required bool requireBlockDelimiter,
}) {
  final matcher = TodoCommentMatcher(tags);
  final out = <String, TodoLocalVerifyResult>{};
  for (final path in paths) {
    final readResult = _readTextSync(path, maxBytes: maxBytes);
    if (readResult.missing) {
      out[path] = const TodoLocalVerifyResult.missing();
      continue;
    }
    if (readResult.binary) {
      out[path] = const TodoLocalVerifyResult.binary();
      continue;
    }
    if (readResult.skipped || readResult.text == null) {
      out[path] = const TodoLocalVerifyResult.skipped();
      continue;
    }
    final text = readResult.text!;
    if (requireBlockDelimiter &&
        !TodoCommentMatcher.hasBlockCommentDelimiter(text)) {
      out[path] = const TodoLocalVerifyResult.noBlockComment();
      continue;
    }
    final matches = matcher.matchText(text, maxMatches: maxMatchesPerFile);
    out[path] = TodoLocalVerifyResult.matched(matches);
  }
  return out;
}

({bool missing, bool binary, bool skipped, String? text}) _readTextSync(
  String path, {
  required int maxBytes,
}) {
  final RandomAccessFile file;
  try {
    file = File(path).openSync();
  } on PathNotFoundException {
    return (missing: true, binary: false, skipped: false, text: null);
  } on FileSystemException {
    return (missing: false, binary: false, skipped: true, text: null);
  }
  try {
    final length = file.lengthSync();
    if (length == 0) {
      return (missing: false, binary: false, skipped: false, text: '');
    }
    if (length > maxBytes) {
      return (missing: false, binary: false, skipped: true, text: null);
    }
    final buffer = Uint8List(length);
    var end = _readInto(file, buffer, 0, min(length, _headBytes));
    if (_utf16(buffer, end) case final bigEndian?) {
      end += _readInto(file, buffer, end, length);
      return (
        missing: false,
        binary: false,
        skipped: false,
        text: _decodeUtf16(buffer, end, bigEndian: bigEndian),
      );
    }
    if (_indexOfNul(buffer, 0, end) >= 0) {
      return (missing: false, binary: true, skipped: false, text: null);
    }
    final head = end;
    end += _readInto(file, buffer, end, length);
    final nul = _indexOfNul(buffer, head, end);
    if (nul >= 0) end = nul;
    final view = Uint8List.sublistView(buffer, 0, end);
    final text = checkUtf8(view).valid
        ? utf8.decode(view, allowMalformed: true)
        : decodeTextBytes(view).text;
    return (missing: false, binary: false, skipped: false, text: text);
  } on FileSystemException {
    return (missing: false, binary: false, skipped: true, text: null);
  } finally {
    file.closeSync();
  }
}

int _readInto(RandomAccessFile file, Uint8List buffer, int start, int end) {
  var at = start;
  while (at < end) {
    final read = file.readIntoSync(buffer, at, end);
    if (read == 0) break;
    at += read;
  }
  return at - start;
}

int _indexOfNul(Uint8List bytes, int start, int end) {
  for (var i = start; i < end; i++) {
    if (bytes[i] == 0) return i;
  }
  return -1;
}

bool? _utf16(Uint8List bytes, int length) {
  if (length < 2) return null;
  if (bytes[0] == 0xFF && bytes[1] == 0xFE) return false;
  if (bytes[0] == 0xFE && bytes[1] == 0xFF) return true;
  return null;
}

String _decodeUtf16(Uint8List bytes, int length, {required bool bigEndian}) {
  final units = Uint16List((length - 2) >> 1);
  for (var i = 0; i < units.length; i++) {
    final a = bytes[2 + 2 * i];
    final b = bytes[3 + 2 * i];
    units[i] = bigEndian ? a << 8 | b : b << 8 | a;
  }
  return String.fromCharCodes(units);
}
