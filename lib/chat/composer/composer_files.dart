import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// A file or folder put into the composer from outside it: dropped on it
/// (from another app, or from the IDE), pasted after a copy, or picked.
@immutable
class ComposerFile {
  const ComposerFile(this.path, {this.directory = false});

  /// Absolute.
  final String path;
  final bool directory;

  String get name => p.basename(path);

  /// Whether it may be a picture to show the agent, by its name (the
  /// window reads it, see [WindowControls.readImageFile]).
  bool get maybeImage =>
      !directory && _imageExtensions.contains(p.extension(path).toLowerCase());

  static const _imageExtensions = {
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', //
    '.tif', '.tiff', '.heic', '.heif',
  };

  @override
  bool operator ==(Object other) =>
      other is ComposerFile &&
      other.path == path &&
      other.directory == directory;

  @override
  int get hashCode => Object.hash(path, directory);

  @override
  String toString() => 'ComposerFile($path${directory ? '/' : ''})';
}

/// What a drag inside the app carries to the composer (from the IDE's
/// explorer, its tabs…): files, as the system's drags from other apps do.
@immutable
class FileDragData {
  const FileDragData(this.files);

  final List<ComposerFile> files;
}

/// Whether a picture a pasted text refers to by its path (`@/…/shot.png`)
/// goes in as the picture itself: those copied out of a stash (the stashes
/// set it). Any other stays a tag of its path.
bool Function(String path) pastedAsPicture = (_) => false;

/// [path] as the composer shows and sends it: from the project's [root]
/// when it is in the project, else as it is.
String displayPath(String path, String? root) {
  if (root == null || !p.isWithin(root, path)) return path;
  return p.relative(path, from: root);
}

/// A file or folder as a message's text refers to it: `@lib/main.dart`, a
/// folder with a separator after it (`@lib/chat/`), and, with characters
/// that would end it early (a space, CJK…), quoted: `@"My Docs/notes.md"`.
/// See [parseFileReference].
String fileReferenceText(String path, {bool directory = false}) {
  if (directory && !_endsInSeparator(path)) {
    path += path.contains('/') || !path.contains(r'\') ? '/' : r'\';
  }
  return _unquoted.hasMatch(path) && !_trailing.hasMatch(path)
      ? '@$path'
      : '@"$path"';
}

bool _endsInSeparator(String path) => path.endsWith('/') || path.endsWith(r'\');

/// What a path in a message's text is written with, unquoted.
final _unquoted = RegExp(r'^[A-Za-z0-9_./\\:~+\-]+$');

/// Ends of a sentence after a path rather than part of it.
final _trailing = RegExp(r'[.:]$');

/// The file or folder an `@` at [at] of [text] refers to (see
/// [fileReferenceText]), and where its reference ends; null when what
/// follows is no path: a word (`@override`, a handle) has neither a slash
/// nor a dot.
({String path, bool directory, int end})? parseFileReference(
  String text,
  int at,
) {
  if (at >= text.length || text[at] != '@') return null;
  final start = at + 1;
  String path;
  int end;
  if (start < text.length && text[start] == '"') {
    var close = -1;
    for (var i = start + 1; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x0A) return null; // '\n'
      if (code == 0x22) {
        // '"'
        close = i;
        break;
      }
    }
    if (close < 0) return null;
    path = text.substring(start + 1, close);
    end = close + 1;
  } else {
    end = start;
    while (end < text.length && _unquoted.hasMatch(text[end])) {
      end++;
    }
    // `see @lib/main.dart.` ends the sentence, not the name.
    while (end > start && _trailing.hasMatch(text[end - 1])) {
      end--;
    }
    path = text.substring(start, end);
    if (!path.contains('/') && !path.contains(r'\') && !path.contains('.')) {
      return null;
    }
  }
  final directory = _endsInSeparator(path);
  if (directory) path = path.substring(0, path.length - 1);
  if (path.isEmpty) return null;
  return (path: path, directory: directory, end: end);
}

/// What a message carries after its text (see [codeAppendix]), its text
/// referring to it by [reference]: lines of a file, or a long paste.
sealed class AppendedText {
  const AppendedText();

  /// How the message's text refers to it, in brackets.
  String get reference;

  /// The line over its [content] after the message's text: its
  /// [reference], and what it is where that does not say.
  String get header => reference;

  /// What goes after the message's text.
  String get content;
}

/// Lines of a file, copied from the IDE's editor and pasted into the
/// composer: the message refers to them as `[lib/main.dart:12-30]`, and
/// carries them after its text (see [codeAppendix]).
@immutable
class CodeReference extends AppendedText {
  const CodeReference({
    required this.path,
    required this.start,
    required this.end,
    required this.code,
  });

  /// As shown and sent (see [displayPath]).
  final String path;

  /// The first and last line, from 1.
  final int start;
  final int end;
  final String code;

  /// `lib/main.dart:12-30`, or `lib/main.dart:12` for one line.
  String get label => start == end ? '$path:$start' : '$path:$start-$end';

  /// How the message's text refers to it: `[lib/main.dart:12-30]`.
  @override
  String get reference => '[$label]';

  @override
  String get content => code;

  Map<String, Object> toJson() => {
    'path': path,
    'start': start,
    'end': end,
    'code': code,
  };

  static CodeReference fromJson(Map<String, Object?> json) => CodeReference(
    path: json['path'] as String,
    start: json['start'] as int,
    end: json['end'] as int,
    code: json['code'] as String,
  );

  CodeReference withPath(String path) =>
      CodeReference(path: path, start: start, end: end, code: code);

  @override
  bool operator ==(Object other) =>
      other is CodeReference &&
      other.path == path &&
      other.start == start &&
      other.end == end &&
      other.code == code;

  @override
  int get hashCode => Object.hash(path, start, end, code);
}

/// Text too long to paste into the composer as it is (laying it out there
/// would hang the window, see [isLong]): the message refers to it as
/// `[Pasted text #1 +120 lines]`, as Claude Code's own input does, and
/// carries it after its text (see [codeAppendix]); or, longer still, where
/// it is kept ([file], see PasteStore).
///
/// Or text [quoted] from the conversation (its selection's Quote), which
/// goes as a paste does, whatever its length: `[Quote #1]`, numbered apart
/// from the pastes, and said to be the user's quote where it goes after the
/// message's text.
@immutable
class PastedText extends AppendedText {
  const PastedText({
    required this.number,
    required this.text,
    this.file,
    this.lines,
    this.quoted = false,
  });

  /// Of the pastes in the message (or of its quotes), from 1.
  final int number;

  /// Quoted from the conversation, not pasted.
  final bool quoted;

  /// What was pasted; empty for one kept in a [file], until read.
  final String text;

  /// Where it is kept, when it was too long to send (absolute, on this
  /// machine): the message names it for the agent to read.
  final String? file;

  /// A kept one's [extraLines], its text not at hand.
  final int? lines;

  /// This, kept at [path].
  PastedText storedAt(String path) => PastedText(
    number: number,
    text: '',
    file: path,
    lines: extraLines,
    quoted: quoted,
  );

  /// This, as the message's paste (or quote) [number].
  PastedText numbered(int number) => PastedText(
    number: number,
    text: text,
    file: file,
    lines: lines,
    quoted: quoted,
  );

  /// Pasted as a tag past this many characters…
  static const maxLength = 1000;

  /// …or line breaks.
  static const maxLineBreaks = 20;

  /// Whether pasting [text] puts it in as a tag rather than as text.
  static bool isLong(String text) =>
      text.length > maxLength || hasMoreNewlinesThan(text, maxLineBreaks);

  /// Its line breaks, the last one aside: the lines past the first.
  int get extraLines {
    if (lines case final lines?) return lines;
    return countExtraLines(text);
  }

  /// `[Pasted text #1 +120 lines]`, or `[Pasted text #1]` for one line; a
  /// quote's, `[Quote #1]`.
  @override
  String get reference => switch (extraLines) {
    _ when quoted => '[Quote #$number]',
    0 => '[Pasted text #$number]',
    1 => '[Pasted text #$number +1 line]',
    final lines => '[Pasted text #$number +$lines lines]',
  };

  /// A quote's says whose it is and where from, for the agent to take it
  /// as the user's pointing at those words, not as text to work on.
  @override
  String get header => quoted ? '$reference $quoteNote' : reference;

  static const quoteNote =
      '(text the user selected and quoted from the '
      'conversation)';

  /// The text, or where it is kept (see [keptNote]).
  @override
  String get content => switch (file) {
    final file? => keptNote(file),
    null => text,
  };

  /// What a message says in place of a paste kept at [path].
  static String keptNote(String path) =>
      'Too long to include here, saved in full to `$path`: read it from '
      'there.';

  static final _keptNote = RegExp(
    r'^Too long to include here, saved in full to `([^`]+)`: read it from '
    r'there\.$',
  );

  Map<String, Object> toJson() => {
    'number': number,
    'text': text,
    'file': ?file,
    'lines': ?lines,
    if (quoted) 'quoted': true,
  };

  static PastedText fromJson(Map<String, Object?> json) => PastedText(
    number: json['number'] as int,
    text: json['text'] as String,
    file: json['file'] as String?,
    lines: json['lines'] as int?,
    quoted: json['quoted'] == true,
  );

  @override
  bool operator ==(Object other) =>
      other is PastedText &&
      other.number == number &&
      other.text == text &&
      other.file == file &&
      other.lines == lines &&
      other.quoted == quoted;

  @override
  int get hashCode => Object.hash(number, text, file, lines, quoted);
}

/// A stash (see lib/stash/), put in the composer by `@` or dragged there:
/// the message refers to it as `[Stash #12]`, and carries its text after
/// its own (see [codeAppendix]), so that an agent on any host can read it.
@immutable
class StashReference extends AppendedText {
  const StashReference({required this.id, required this.text, this.title = ''});

  /// Its number.
  final int id;

  /// What it says, as markdown (its pictures by their absolute paths).
  final String text;

  /// What the tag shows beside its number; not sent.
  final String title;

  /// `[Stash #12]`.
  @override
  String get reference => '[Stash #$id]';

  @override
  String get content => text;

  Map<String, Object> toJson() => {'id': id, 'text': text, 'title': title};

  static StashReference fromJson(Map<String, Object?> json) => StashReference(
    id: json['id'] as int,
    text: json['text'] as String,
    title: json['title'] as String? ?? '',
  );

  @override
  bool operator ==(Object other) =>
      other is StashReference && other.id == id && other.text == text;

  @override
  int get hashCode => Object.hash(id, text);
}

/// What is dragged from the stash's page to a composer.
@immutable
class StashDragData {
  const StashDragData(this.references);

  final List<StashReference> references;
}

/// What the IDE's editor copied last, with where it is from: pasted into the
/// composer while the clipboard still holds it, it goes in as a reference
/// to those lines rather than as their text.
abstract final class CopiedCode {
  static CodeReference? _last;

  /// The editor copied [code], lines [start] to [end] of [path] (absolute).
  static void record({
    required String path,
    required int start,
    required int end,
    required String code,
  }) => _last = CodeReference(path: path, start: start, end: end, code: code);

  /// The copy [text] is, if the editor made it: a copy from elsewhere since
  /// has replaced it on the clipboard otherwise.
  static CodeReference? matching(String text) {
    final last = _last;
    if (last == null || text.isEmpty) return null;
    String normalized(String text) => text.replaceAll('\r\n', '\n');
    return normalized(last.code) == normalized(text) ? last : null;
  }

  /// A copy that does not refer to a host file supersedes the old reference.
  static void clear() => _last = null;
}

/// The code (and long pastes) a message refers to, as it is sent after the
/// message's text: after an empty line, each reference in brackets on a
/// line of its own (its [AppendedText.header]), then its lines between
/// fences of backticks; a paste kept in a file, where it is (see
/// [PastedText.keptNote]).
String codeAppendix(Iterable<AppendedText> references) {
  final buffer = StringBuffer();
  for (final reference in references) {
    if (reference case PastedText(file: _?)) {
      buffer
        ..write('\n\n')
        ..write(reference.header)
        ..write('\n')
        ..write(reference.content);
      continue;
    }
    final fence = _fenceFor(reference.content);
    var code = reference.content.replaceAll('\r\n', '\n');
    if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
    buffer
      ..write('\n\n')
      ..write(reference.header)
      ..write('\n')
      ..write(fence)
      ..write('\n')
      ..write(code)
      ..write('\n')
      ..write(fence);
  }
  return buffer.toString();
}

/// Three backticks, or one more than the longest run of them in [code], so
/// that no line of it closes the fence.
String _fenceFor(String code) {
  var longest = 0;
  for (final run in RegExp('`+').allMatches(code)) {
    if (run.end - run.start > longest) longest = run.end - run.start;
  }
  return '`' * (longest < 3 ? 3 : longest + 1);
}

/// [text] without the [codeAppendix] at its end, and the references in it
/// by their [CodeReference.reference]. Only blocks whose reference the text
/// before them makes are taken: anything else is the message's own.
({String body, Map<String, AppendedText> references}) splitCodeAppendix(
  String text,
) {
  final found = <AppendedText>[];
  var body = text;
  while (true) {
    final block = _lastBlock(body);
    if (block == null || !block.body.contains(block.reference.reference)) {
      break;
    }
    found.insert(0, block.reference);
    body = block.body;
  }
  return (body: body, references: {for (final r in found) r.reference: r});
}

final _referenceLine = RegExp(r'^\[(.+):(\d+)(?:-(\d+))?\]$');
final _pastedLine = RegExp(r'^\[Pasted text #(\d+)(?: \+(\d+) lines?)?\]$');
final _quoteLine = RegExp(
  '^\\[Quote #(\\d+)\\] ${RegExp.escape(PastedText.quoteNote)}\$',
);
final _stashLine = RegExp(r'^\[Stash #(\d+)\]$');

/// Whether [text] has strictly more than [limit] `\n` line breaks, without
/// scanning the rest of [text] once exceeded.
bool hasMoreNewlinesThan(String text, int limit) {
  var count = 0;
  var at = 0;
  while (true) {
    final nl = text.indexOf('\n', at);
    if (nl < 0) return false;
    if (++count > limit) return true;
    at = nl + 1;
  }
}

/// Counts line breaks in [text], ignoring a single trailing `\n`.
int countExtraLines(String text) {
  final end = text.endsWith('\n') ? text.length - 1 : text.length;
  var count = 0;
  var at = 0;
  while (at < end) {
    final nl = text.indexOf('\n', at);
    if (nl < 0 || nl >= end) break;
    count++;
    at = nl + 1;
  }
  return count;
}

bool _isOnlyBackticks(String line) {
  if (line.length < 3) return false;
  for (var i = 0; i < line.length; i++) {
    if (line.codeUnitAt(i) != 0x60) return false;
  }
  return true;
}

/// The last block of a [codeAppendix] at the end of [text], and the text
/// before it; null when it does not end in one.
({String body, AppendedText reference})? _lastBlock(String text) {
  final lastNl = text.lastIndexOf('\n');
  final lastLine = lastNl < 0 ? text : text.substring(lastNl + 1);
  // A paste kept in a file: an empty line, its reference, where it is.
  if (PastedText._keptNote.firstMatch(lastLine) case final kept?) {
    if (lastNl <= 0) return null;
    final headerNl = text.lastIndexOf('\n', lastNl - 1);
    if (headerNl < 0) return null;
    // The line before header must be empty (at index 0 or preceded by '\n').
    if (headerNl > 0 && text.codeUnitAt(headerNl - 1) != 0x0A) return null;
    final header = text.substring(headerNl + 1, lastNl);
    final quote = _quoteLine.firstMatch(header);
    final match = quote ?? _pastedLine.firstMatch(header);
    if (match == null) return null;
    return (
      body: headerNl == 0 ? '' : text.substring(0, headerNl - 1),
      reference: PastedText(
        number: int.parse(match[1]!),
        text: '',
        file: kept[1],
        lines: quote == null ? int.parse(match[2] ?? '0') : null,
        quoted: quote != null,
      ),
    );
  }
  if (!_isOnlyBackticks(lastLine) || lastNl <= 0) return null;
  final fence = lastLine;
  // No line of the code is the fence (see [_fenceFor]).
  final needle = '\n$fence\n';
  final found = text.lastIndexOf(needle, lastNl);
  if (found < 2) return null;
  // An empty line, the reference, the opening fence.
  final headerNl = text.lastIndexOf('\n', found - 1);
  if (headerNl < 1 || text.codeUnitAt(headerNl - 1) != 0x0A) return null;
  final header = text.substring(headerNl + 1, found);
  final openEnd = found + 1 + fence.length;
  final content = openEnd >= lastNl ? '' : text.substring(openEnd + 1, lastNl);
  final AppendedText reference;
  if (_pastedLine.firstMatch(header) case final match?) {
    reference = PastedText(number: int.parse(match[1]!), text: content);
    // Its count of lines is the text's own.
    if (reference.reference != header) return null;
  } else if (_quoteLine.firstMatch(header) case final match?) {
    reference = PastedText(
      number: int.parse(match[1]!),
      text: content,
      quoted: true,
    );
  } else if (_stashLine.firstMatch(header) case final match?) {
    reference = StashReference(id: int.parse(match[1]!), text: content);
  } else if (_referenceLine.firstMatch(header) case final match?) {
    final start = int.parse(match[2]!);
    reference = CodeReference(
      path: match[1]!,
      start: start,
      end: match[3] == null ? start : int.parse(match[3]!),
      code: content,
    );
  } else {
    return null;
  }
  return (body: text.substring(0, headerNl - 1), reference: reference);
}
