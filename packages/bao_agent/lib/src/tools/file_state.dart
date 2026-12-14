import 'dart:io';

import '../encoding/encoding_detector.dart';
import '../encoding/text_encodings.dart';

/// A file as the agent last read or wrote it: what it held, and when it
/// was last changed then. An edit is refused when the file changed since.
class FileRecord {
  const FileRecord({
    required this.content,
    required this.modified,
    this.offset,
    this.limit,
    this.shownBy,
  });

  final String content;
  final DateTime modified;

  /// The part read, when not all of it was.
  final int? offset;
  final int? limit;

  bool get partial => offset != null || limit != null;

  /// The Read call whose result showed it to the model, while that result
  /// is still in the conversation: a read the same again is not repeated.
  final String? shownBy;

  /// This record, no longer in the conversation the model sees.
  FileRecord get unshown => shownBy == null
      ? this
      : FileRecord(
          content: content,
          modified: modified,
          offset: offset,
          limit: limit,
        );
}

/// The files an agent has read, by path.
class ReadFileState {
  final Map<String, FileRecord> _records = {};

  FileRecord? operator [](String path) => _records[path];

  void operator []=(String path, FileRecord record) => _records[path] = record;

  void remove(String path) => _records.remove(path);

  Iterable<String> get paths => _records.keys;

  void clear() => _records.clear();

  /// A state of its own that starts with what this one has read (a
  /// subagent's, which may change what its caller read).
  /// What it was shown is not in that agent's conversation.
  ReadFileState copy() => ReadFileState()
    .._records.addAll({
      for (final MapEntry(:key, :value) in _records.entries) key: value.unshown,
    });

  /// What was read is no longer in the conversation (compacted, rewound):
  /// the next read of it is given in full.
  void forgetShown() {
    for (final MapEntry(:key, :value) in _records.entries.toList()) {
      _records[key] = value.unshown;
    }
  }

  /// What is wrong with changing [path] now: not read, or changed since.
  /// Null when it may be changed.
  String? staleness(String path) {
    final record = _records[path];
    if (record == null) {
      return 'This file has not been read in this conversation: read it before '
          'changing it.';
    }
    final file = File(path);
    if (!file.existsSync()) return null;
    final modified = file.lastModifiedSync();
    if (modified.isAfter(record.modified)) {
      // Touched, not changed (a formatter that left it as it was): fine.
      if (!record.partial) {
        try {
          if (readText(file).text == record.content) return null;
        } on FileSystemException {
          // Said below.
        }
      }
      return 'The file has changed since it was read (the user, or a tool '
          'such as a formatter, touched it): read it again, then make the '
          'change.';
    }
    return null;
  }
}

/// A text file's content, its line endings made `\n`, and what it had.
class FileText {
  const FileText(this.text, {this.crlf = false, this.encoding = 'utf8'});

  final String text;

  /// Whether its lines ended `\r\n`: written back so.
  final bool crlf;

  /// Canonical encoding id from [TextEncodings] (e.g. `utf8`, `utf8bom`,
  /// `utf16le`, `utf16be`, `gbk`, `shiftjis`, …).
  final String encoding;

  /// [content] as it is to be written to a file read as this one was.
  List<int> encode(String content) {
    final text = crlf
        ? content.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n')
        : content;
    return TextEncodings.encode(text, encoding);
  }
}

/// [file]'s text in its detected encoding, its line endings made `\n`.
FileText readText(File file) => decodeText(file.readAsBytesSync());

FileText decodeText(List<int> bytes) {
  final decoded = decodeTextBytes(bytes);
  final crlf = decoded.text.contains('\r\n');
  return FileText(
    crlf ? decoded.text.replaceAll('\r\n', '\n') : decoded.text,
    crlf: crlf,
    encoding: decoded.encoding,
  );
}

/// Whether [bytes] (the start of a file) look like anything but text.
bool looksBinary(List<int> bytes) => isBinaryBytes(bytes);

/// [lines] numbered from [first]: each its number, a tab, the line.
String numberLines(List<String> lines, int first) {
  final out = StringBuffer();
  for (final (i, line) in lines.indexed) {
    if (i > 0) out.write('\n');
    out.write('${first + i}\t$line');
  }
  return out.toString();
}

/// The lines around [newText]'s place in [content] (where an edit put
/// it), numbered: what the model is shown of its edit.
String snippetAround(String content, String newText, {int context = 4}) {
  final lines = content.split('\n');
  var at = newText.isEmpty ? -1 : content.indexOf(newText);
  if (at < 0) at = 0;
  final startLine = '\n'.allMatches(content.substring(0, at)).length;
  final spanned = '\n'.allMatches(newText).length;
  final from = (startLine - context).clamp(0, lines.length);
  final to = (startLine + spanned + context + 1).clamp(0, lines.length);
  return numberLines(lines.sublist(from, to), from + 1);
}
