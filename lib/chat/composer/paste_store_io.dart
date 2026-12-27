import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../platform/data_dir.dart';

String? pastesDirectory() => DataDirectory.current.pastesDir;

String? savePaste(String text) =>
    _savePasteTo(DataDirectory.current.pastesDir, text);

Future<String?> savePasteAsync(String text) {
  final dir = DataDirectory.current.pastesDir;
  return Isolate.run(() => _savePasteTo(dir, text));
}

String? _savePasteTo(String dir, String text) {
  final bytes = utf8.encode(text);
  final hash = sha256.convert(bytes).toString();
  final file = File(p.join(dir, '${hash.substring(0, 20)}.txt'));
  try {
    // Pasted again: the one kept.
    if (!file.existsSync()) {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
    }
    return file.path;
  } on FileSystemException {
    return null;
  }
}

String? saveImage(Uint8List bytes, String extension) {
  final hash = sha256.convert(bytes).toString();
  final file = File(
    p.join(
      DataDirectory.current.pastesDir,
      'images',
      '${hash.substring(0, 20)}.$extension',
    ),
  );
  try {
    // Sent again: the one kept.
    if (!file.existsSync()) {
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
    }
    return file.path;
  } on FileSystemException {
    return null;
  }
}

Future<String?> readPaste(String path) async {
  for (final candidate in _candidates(path)) {
    try {
      return await File(candidate).readAsString();
    } on Object {
      // Not there.
    }
  }
  return null;
}

String? readPasteNow(String path) {
  for (final candidate in _candidates(path)) {
    try {
      return File(candidate).readAsStringSync();
    } on Object {
      // Not there.
    }
  }
  return null;
}

Uint8List? readImageNow(String path) {
  for (final candidate in _imageCandidates(path)) {
    try {
      return File(candidate).readAsBytesSync();
    } on Object {
      // Not there.
    }
  }
  return null;
}

// A message may have come from another machine or contain a hand-written
// appendix. Only the app's own paste names can be resolved, even when the
// data directory has moved. Never follow a link out of that directory.
final _pasteName = RegExp(r'^[0-9a-f]{20}\.txt$');

Iterable<String> _candidates(String path) sync* {
  final name = p.basename(path);
  if (!_pasteName.hasMatch(name)) return;
  final file = p.join(DataDirectory.current.pastesDir, name);
  if (FileSystemEntity.typeSync(file, followLinks: false) ==
      FileSystemEntityType.file) {
    yield file;
  }
}

Set<String> _imageCandidates(String path) => {
  path,
  p.join(DataDirectory.current.pastesDir, 'images', p.basename(path)),
};
