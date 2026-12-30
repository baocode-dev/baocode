import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_remote/local.dart';
import 'package:path/path.dart' as p;

import '../platform/data_dir.dart';
import 'file_service.dart';
import 'host_paths.dart';

export 'package:bao_remote/local.dart'
    show listProjectFilesSync, readFileBytes, walkProjectFiles, watchDirectory;

class LocalIdeFileService extends LocalFiles implements IdeEncodedFiles {
  LocalIdeFileService(super.root);
}

/// How many bytes the file at [path] takes.
Future<int> fileByteSize(String path) => File(path).length();

/// A lightweight version token for [path] (modified timestamp and byte size),
/// or null when the file does not exist or cannot be stat'd.
Future<Object?> fileStamp(String path) async {
  try {
    final stat = await File(path).stat();
    if (stat.type == FileSystemEntityType.notFound) return null;
    return (stat.modified.microsecondsSinceEpoch, stat.size);
  } on Object {
    return null;
  }
}

/// The file at [path]'s size, and its bytes read [length] at a time as
/// they are listened for (it opened only then). When [offset] is within the
/// file (and matches [expectedSize] when provided), seeks to [offset] and
/// streams only the remaining bytes.
Future<({int size, int totalSize, int offset, Stream<Uint8List> bytes})>
readFilePieces(
  String path,
  int length, {
  int offset = 0,
  int? expectedSize,
}) async {
  final file = File(path);
  final totalSize = await file.length();
  final effectiveOffset =
      offset > 0 &&
          (expectedSize != null
              ? expectedSize == totalSize && offset <= totalSize
              : offset < totalSize)
      ? offset
      : 0;
  final remaining = totalSize - effectiveOffset;
  if (remaining == 0) {
    return (
      size: 0,
      totalSize: totalSize,
      offset: effectiveOffset,
      bytes: const Stream<Uint8List>.empty(),
    );
  }
  Stream<Uint8List> bytes() async* {
    final handle = await file.open();
    try {
      if (effectiveOffset > 0) {
        await handle.setPosition(effectiveOffset);
      }
      var left = remaining;
      while (left > 0) {
        final piece = await handle.read(left < length ? left : length);
        if (piece.isEmpty) break;
        left -= piece.length;
        yield piece;
      }
    } finally {
      await handle.close();
    }
  }

  return (
    size: remaining,
    totalSize: totalSize,
    offset: effectiveOffset,
    bytes: bytes(),
  );
}

/// [bytes] written to the file at [path] as they come; nothing left of it
/// when they fail.
Future<void> writeFilePieces(String path, Stream<Uint8List> bytes) async {
  final file = File(path);
  final sink = file.openWrite();
  try {
    await sink.addStream(bytes);
    await sink.close();
  } on Object {
    await sink.close().catchError((Object _) {});
    await file.delete().catchError((Object _) => file);
    rethrow;
  }
}

Future<void> uploadTo(
  IdeFileService files,
  List<({String from, String to})> items, {
  TransferProgress? onProgress,
  FileProgress? onFile,
  Future<void>? cancel,
}) async {
  var cancelled = false;
  unawaited(cancel?.then((_) => cancelled = true));
  void check() {
    if (cancelled) throw const TransferCancelledException();
  }

  final folders = <String>[];
  final copies = <({String from, String to})>[];
  Future<void> walk(String from, String to) async {
    check();
    switch (await FileSystemEntity.type(from)) {
      case FileSystemEntityType.directory:
        folders.add(to);
        await for (final entry in Directory(from).list(followLinks: false)) {
          // A link to a folder is left out: it may lead back up.
          if (entry is Link && await FileSystemEntity.isDirectory(entry.path)) {
            continue;
          }
          await walk(
            entry.path,
            hostPathsFor(to).join(to, p.basename(entry.path)),
          );
        }
      case FileSystemEntityType.file:
        copies.add((from: from, to: to));
      default:
        throw IdeFileNotFoundException(from);
    }
  }

  for (final (:from, :to) in items) {
    await walk(from, to);
  }
  for (final folder in folders) {
    check();
    await files.create(folder, directory: true);
  }
  onProgress?.call(0, copies.length);
  for (final (i, (:from, :to)) in copies.indexed) {
    check();
    await _upload(
      files,
      from,
      to,
      onFile: onFile,
      isCancelled: () => cancelled,
    );
    onProgress?.call(i + 1, copies.length);
  }
}

/// Writes [from], a file here, to [to] through [files]: a stretch at a
/// time where it can be, nothing left of it when given up or failed.
Future<void> _upload(
  IdeFileService files,
  String from,
  String to, {
  FileProgress? onFile,
  required bool Function() isCancelled,
}) async {
  final ranges = files is IdeRangeFiles ? files as IdeRangeFiles : null;
  final handle = await File(from).open();
  var made = false;
  try {
    final size = await handle.length();
    if (ranges == null || size <= _rangeLength) {
      await files.writeBytes(to, await handle.read(size));
      onFile?.call(size, size);
      return;
    }
    var offset = 0;
    while (offset < size) {
      if (isCancelled()) throw const TransferCancelledException();
      final bytes = await handle.read(_rangeLength);
      if (bytes.isEmpty) break;
      if (offset == 0) {
        await files.writeBytes(to, bytes);
        made = true;
      } else {
        await ranges.appendBytes(to, offset, bytes);
      }
      offset += bytes.length;
      onFile?.call(offset, size);
    }
    made = false;
  } finally {
    await handle.close();
    // Part of it there: gone again.
    if (made) await files.delete(to).catchError((Object _) {});
  }
}

Future<void> downloadFrom(
  IdeHostFiles files,
  List<({String from, String to, bool directory})> items, {
  TransferProgress? onProgress,
  FileProgress? onFile,
  Future<void>? cancel,
}) async {
  var cancelled = false;
  unawaited(cancel?.then((_) => cancelled = true));
  void check() {
    if (cancelled) throw const TransferCancelledException();
  }

  final folders = <String>[];
  final copies = <({String from, String to})>[];
  Future<void> walk(String from, String to, {required bool directory}) async {
    if (!directory) {
      copies.add((from: from, to: to));
      return;
    }
    folders.add(to);
    for (final entry in await files.list(from)) {
      await walk(
        entry.path,
        p.join(to, entry.name),
        directory: entry.isDirectory,
      );
    }
  }

  for (final (:from, :to, :directory) in items) {
    check();
    await walk(from, to, directory: directory);
  }
  for (final folder in folders) {
    await Directory(folder).create(recursive: true);
  }
  onProgress?.call(0, copies.length);
  for (final (i, (:from, :to)) in copies.indexed) {
    check();
    await _download(files, from, to, onFile: onFile, cancel: cancel);
    onProgress?.call(i + 1, copies.length);
  }
}

/// How much of a file one request reads: small enough that the agent's
/// messages on the same connection are not held up long behind it.
const _rangeLength = 512 * 1024;

/// Downloads [from] beside [to]. Only a complete, closed file replaces [to].
Future<void> _download(
  IdeHostFiles files,
  String from,
  String to, {
  FileProgress? onFile,
  Future<void>? cancel,
}) async {
  var cancelled = false;
  unawaited(cancel?.then((_) => cancelled = true));
  void check() {
    if (cancelled) throw const TransferCancelledException();
  }

  Future<int> receive(RandomAccessFile output) async {
    check();
    final ranges = files is IdeRangeFiles ? files as IdeRangeFiles : null;
    if (ranges == null) {
      final bytes = await files.readBytes(from);
      check();
      await output.writeFrom(bytes);
      return bytes.length;
    }
    int? expected;
    var offset = 0;
    do {
      final (:bytes, :size) = await ranges.readRange(
        from,
        offset,
        _rangeLength,
        cancel: cancel,
      );
      check();
      expected ??= size;
      if (size != expected ||
          bytes.length > expected - offset ||
          bytes.length > _rangeLength) {
        throw FileSystemException('Inconsistent download size', from);
      }
      if (bytes.isEmpty && offset < expected) {
        throw FileSystemException('Unexpected end of file', from);
      }
      await output.writeFrom(bytes);
      check();
      offset += bytes.length;
      onFile?.call(offset, expected);
    } while (offset < expected);
    return expected;
  }

  void ensureRegularOrAbsent(FileSystemEntityType type) {
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw FileSystemException('Expected a regular file', to);
    }
  }

  // Fail fast before staging or transferring when [to] is already a symlink,
  // directory, or other non-regular entry.
  ensureRegularOrAbsent(await FileSystemEntity.type(to, followLinks: false));

  final parent = await File(to).parent.create(recursive: true);
  final staging = await parent.createTemp('.baocode-download-');
  try {
    final part = File(p.join(staging.path, 'part'));
    final output = await part.open(mode: FileMode.write);
    final int expected;
    try {
      expected = await receive(output);
      await output.flush();
    } on Object {
      check();
      rethrow;
    } finally {
      await output.close();
    }
    final staged = await part.stat();
    if (staged.size != expected) {
      throw FileSystemException('Incomplete download', from);
    }

    // A rename installs the staged file's permissions along with its bytes.
    final type = await FileSystemEntity.type(to, followLinks: false);
    if (type == FileSystemEntityType.file &&
        (Platform.isMacOS || Platform.isLinux)) {
      final current = await FileStat.stat(to);
      if (current.type != type) throw IdeFileConflictException(to);
      final mode = current.mode & 0x1ff;
      if (mode != (staged.mode & 0x1ff)) {
        final result = await runCommandOnProcessIsolate('chmod', [
          '--',
          mode.toRadixString(8),
          part.path,
        ]);
        if (result.exitCode != 0) throw IdeFileAccessDeniedException(to);
      }
    }
    check();
    ensureRegularOrAbsent(type);
    await part.rename(to);
  } finally {
    await staging.delete(recursive: true).catchError((Object _) => staging);
  }
}

/// How long downloads for other apps are kept: pasted or dropped, they
/// were copied from there.
const _downloadsKept = Duration(days: 1);

Future<String> newDownloadFolder() async {
  final downloads = Directory(
    p.join(DataDirectory.current.cacheDir, 'remote-files'),
  );
  final now = DateTime.now();
  if (await downloads.exists()) {
    await for (final old in downloads.list()) {
      try {
        if (now.difference((await old.stat()).modified) > _downloadsKept) {
          await old.delete(recursive: true);
        }
      } on FileSystemException {
        // In use, or gone: left for another time.
      }
    }
  }
  final folder = Directory(
    p.join(downloads.path, '${now.microsecondsSinceEpoch}'),
  );
  await folder.create(recursive: true);
  return folder.path;
}

Future<void> saveCopyTo(
  IdeFileService files,
  String from,
  String to, {
  String? text,
  FileProgress? onFile,
  Future<void>? cancel,
}) async {
  final file = File(to);
  if (text != null) {
    await file.writeAsString(text);
  } else if (files is IdeHostFiles) {
    await _download(files, from, to, onFile: onFile, cancel: cancel);
  } else if (!p.equals(from, to)) {
    await File(from).copy(to);
  }
}
