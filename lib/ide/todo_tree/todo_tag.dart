import 'dart:ui';

import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:flutter/foundation.dart';

/// Default comment tags scanned by the built-in Todo Tree and highlighted in
/// editors.
const List<String> defaultTodoTags = [
  'TODO',
  'FIXME',
  'BUG',
  'HACK',
  'NOTE',
  'XXX',
];

/// Valid custom tag characters: starts with an ASCII letter, followed by
/// letters, digits, `_`, or `-` (capped to avoid pathological regexes).
final _validTagPattern = RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,31}$');

/// Normalizes a user-supplied tag list: trims whitespace, uppercases tags,
/// removes invalid or duplicate entries while preserving order, and falls back
/// to [defaultTodoTags] if nothing valid remains.
List<String> normalizeTodoTags(
  Iterable<String> raw, {
  bool fallbackToDefault = true,
}) {
  final seen = <String>{};
  final normalized = <String>[];
  for (final entry in raw) {
    final trimmed = entry.trim();
    if (trimmed.isEmpty || !_validTagPattern.hasMatch(trimmed)) continue;
    final upper = trimmed.toUpperCase();
    if (seen.add(upper)) normalized.add(upper);
  }
  if (normalized.isEmpty && fallbackToDefault) {
    return List<String>.unmodifiable(defaultTodoTags);
  }
  return List<String>.unmodifiable(normalized);
}

/// Parses a comma- or whitespace-separated tag string (e.g. `TODO, FIXME, PERF`)
/// into normalized uppercase tags.
List<String> parseTodoTagInput(String input, {bool fallbackToDefault = true}) =>
    normalizeTodoTags(
      input.split(RegExp(r'[\s,，;；]+')),
      fallbackToDefault: fallbackToDefault,
    );

/// Semantic colors for a Todo comment tag in both editor highlights and the
/// Todo Tree sidebar.
@immutable
class TodoTagStyle {
  const TodoTagStyle({
    required this.foreground,
    required this.background,
    required this.ruler,
  });

  final Color foreground;
  final Color background;
  final Color ruler;
}

const _darkCustomPalette = [
  TodoTagStyle(
    foreground: Color(0xFF93C5FD),
    background: Color(0x2860A5FA),
    ruler: Color(0xB360A5FA),
  ),
  TodoTagStyle(
    foreground: Color(0xFFC4B5FD),
    background: Color(0x28A78BFA),
    ruler: Color(0xB3A78BFA),
  ),
  TodoTagStyle(
    foreground: Color(0xFF6EE7B7),
    background: Color(0x2434D399),
    ruler: Color(0xB334D399),
  ),
  TodoTagStyle(
    foreground: Color(0xFFF9A8D4),
    background: Color(0x26F472B6),
    ruler: Color(0xB3F472B6),
  ),
];

const _lightCustomPalette = [
  TodoTagStyle(
    foreground: Color(0xFF1D4ED8),
    background: Color(0x203B82F6),
    ruler: Color(0xB32563EB),
  ),
  TodoTagStyle(
    foreground: Color(0xFF6D28D9),
    background: Color(0x208B5CF6),
    ruler: Color(0xB37C3AED),
  ),
  TodoTagStyle(
    foreground: Color(0xFF047857),
    background: Color(0x2010B981),
    ruler: Color(0xB3059669),
  ),
  TodoTagStyle(
    foreground: Color(0xFFBE185D),
    background: Color(0x20EC4899),
    ruler: Color(0xB3DB2777),
  ),
];

/// Restrained, high-contrast tag styling for light and dark themes.
TodoTagStyle todoTagStyleFor(String tag, {required bool isDark}) {
  switch (tag.toUpperCase()) {
    case 'TODO':
      return isDark
          ? const TodoTagStyle(
              foreground: Color(0xFFF5C451),
              background: Color(0x29F5C451),
              ruler: Color(0xB3F5C451),
            )
          : const TodoTagStyle(
              foreground: Color(0xFF9A5B00),
              background: Color(0x26F59E0B),
              ruler: Color(0xB3D97706),
            );
    case 'FIXME':
    case 'BUG':
      return isDark
          ? const TodoTagStyle(
              foreground: Color(0xFFF87171),
              background: Color(0x2BF87171),
              ruler: Color(0xBFF87171),
            )
          : const TodoTagStyle(
              foreground: Color(0xFFC81E1E),
              background: Color(0x21EF4444),
              ruler: Color(0xBFDC2626),
            );
    case 'HACK':
    case 'XXX':
      return isDark
          ? const TodoTagStyle(
              foreground: Color(0xFFFB923C),
              background: Color(0x29FB923C),
              ruler: Color(0xB3FB923C),
            )
          : const TodoTagStyle(
              foreground: Color(0xFFB45309),
              background: Color(0x24F97316),
              ruler: Color(0xB3EA580C),
            );
    case 'NOTE':
      return isDark
          ? const TodoTagStyle(
              foreground: Color(0xFF5EEAD4),
              background: Color(0x242DD4BF),
              ruler: Color(0xA62DD4BF),
            )
          : const TodoTagStyle(
              foreground: Color(0xFF0F766E),
              background: Color(0x2114B8A6),
              ruler: Color(0xA60D9488),
            );
    default:
      final palette = isDark ? _darkCustomPalette : _lightCustomPalette;
      var hash = 0;
      for (final unit in tag.toUpperCase().codeUnits) {
        hash = (hash * 31 + unit) & 0x7FFFFFFF;
      }
      return palette[hash % palette.length];
  }
}

/// One matched comment tag on a line.
@immutable
class TodoCommentMatch {
  const TodoCommentMatch({
    required this.tag,
    required this.line,
    required this.tagStart,
    required this.tagEnd,
    required this.text,
    required this.lineText,
  });

  /// Normalized uppercase tag (e.g. `TODO`, `FIXME`).
  final String tag;

  /// Zero-based line index.
  final int line;

  /// Zero-based inclusive UTF-16 column where the tag starts in [lineText].
  final int tagStart;

  /// Zero-based exclusive UTF-16 column where the tag ends in [lineText].
  final int tagEnd;

  /// Cleaned comment message following the tag.
  final String text;

  /// Full line text where the match occurred.
  final String lineText;

  @override
  bool operator ==(Object other) =>
      other is TodoCommentMatch &&
      other.tag == tag &&
      other.line == line &&
      other.tagStart == tagStart &&
      other.tagEnd == tagEnd &&
      other.text == text &&
      other.lineText == lineText;

  @override
  int get hashCode => Object.hash(tag, line, tagStart, tagEnd, text, lineText);
}

/// A match located by UTF-16 offsets inside a [DocumentSnapshot].
@immutable
class TodoSnapshotMatch {
  const TodoSnapshotMatch({
    required this.match,
    required this.startOffset,
    required this.endOffset,
  });

  final TodoCommentMatch match;
  final int startOffset;
  final int endOffset;
}

enum _BlockCommentKind { slashStar, html, tripleDouble, tripleSingle }

/// Matches comment tags while avoiding false positives in code identifiers,
/// string literals, URLs, and normal prose comments.
class TodoCommentMatcher {
  TodoCommentMatcher(Iterable<String> rawTags)
    : tags = normalizeTodoTags(rawTags) {
    // Longest tags first so e.g. `FIXME` or `TODO_NEXT` matches before `TODO`.
    _orderedTags = [...tags]..sort((a, b) => b.length.compareTo(a.length));
    _orderedLower = [for (final t in _orderedTags) t.toLowerCase()];
    final escapedUpper = _orderedTags.map(RegExp.escape).join('|');
    final escapedAnyCase = _orderedTags.map(_caseInsensitiveAscii).join('|');
    // Tag-first pre-filter regex for IdeTextSearch (isCaseSensitive: true).
    // Placing the tag alternation first lets Dart/V8 Irregexp skip non-matching
    // text quickly instead of backtracking at every line start and `;`/`%`/`/`
    // token; the trailing lookbehind verifies comment markers or start-of-line
    // indentation only after a tag token matched. Exact block-comment context
    // and string/URL filtering are enforced by [matchText]/[matchLine].
    // Must not contain literal `\n` so IdeTextQuery keeps `isMultiline == false`
    // and evaluates `^` against every line rather than only file offset 0.
    const prefixLookbehind =
        '(?:(?:\\/\\/|\\/\\*+|<!--+|#|--|;|%|"""|\'\'\'|^[ \\t]*\\*+)[ \\t]*|^[ \\t]*)';
    searchPattern =
        '(?:(?:$escapedUpper)|(?:$escapedAnyCase)(?=[ \\t]*(?:\\([^)]{0,48}\\)[ \\t]*)?[:：]))(?![A-Za-z0-9_])(?<=$prefixLookbehind(?:$escapedAnyCase))';
    quickRegExp = RegExp(
      '(?:$escapedUpper)(?![A-Za-z0-9_])',
      caseSensitive: false,
    );
  }

  /// Configured tags in display order (uppercase).
  final List<String> tags;

  /// Regex source suitable for `IdeTextQuery(..., isRegExp: true, isCaseSensitive: true)`.
  late final String searchPattern;

  /// Whole-document fast check to bail out immediately on files without tags.
  late final RegExp quickRegExp;

  late final List<String> _orderedTags;
  late final List<String> _orderedLower;

  /// Skip extremely long single lines (e.g. minified JS bundles).
  static const maxLineLength = 4096;

  /// Fast whole-text check for any multiline block comment or docstring
  /// delimiter tracked by [matchText] / [matchSnapshot].
  static bool hasBlockCommentDelimiter(String text) =>
      text.contains('/*') ||
      text.contains('<!--') ||
      text.contains('"""') ||
      text.contains("'''");

  /// Whether [lineText] starts (after optional indentation, and optional
  /// leading `*+` block-comment continuation stars such as ` *TODO:`) with a
  /// tag that can only be validated with multiline block-comment context.
  bool mayNeedBlockCommentContext(String lineText) {
    final len = lineText.length;
    if (len == 0 || len > maxLineLength) return false;
    var leading = _skipSpaces(lineText, 0, len);
    if (leading >= len) return false;
    // Handle block-comment continuation lines with leading stars and no space
    // after them (e.g. ` *TODO: fix`, `**FIXME: ...`), while rejecting `*/`.
    if (lineText.codeUnitAt(leading) == 0x2A /* * */ ) {
      var afterStars = leading;
      while (afterStars < len && lineText.codeUnitAt(afterStars) == 0x2A) {
        afterStars++;
      }
      if (afterStars < len &&
          lineText.codeUnitAt(afterStars) == 0x2F /* / */ ) {
        return false;
      }
      leading = _skipSpaces(lineText, afterStars, len);
      if (leading >= len) return false;
    }
    // Quick ASCII letter check: valid tags always start with A-Z / a-z.
    final first = lineText.codeUnitAt(leading);
    final isAsciiLetter =
        (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A);
    if (!isAsciiLetter) return false;
    var bodyEnd = len;
    for (final closer in const ['*/', '-->', '"""', "'''"]) {
      final idx = lineText.indexOf(closer, leading);
      if (idx >= 0 && idx < bodyEnd) bodyEnd = idx;
    }
    return _matchAtCommentStart(lineText, 0, leading, bodyEnd) != null;
  }

  /// Matches comment tags on a single [lineText] (zero-based [line]).
  ///
  /// When [inBlockComment] is true, the start of the line is treated as already
  /// inside an open multiline block comment.
  List<TodoCommentMatch> matchLine(
    String lineText,
    int line, {
    bool inBlockComment = false,
  }) {
    if (lineText.isEmpty || lineText.length > maxLineLength) return const [];
    final (matches, _) = _scanLine(
      lineText,
      line,
      inBlockComment ? _BlockCommentKind.slashStar : null,
    );
    return matches;
  }

  /// Matches all comment tags across a full [text] document, tracking multiline
  /// block comments (`/* ... */`, `<!-- ... -->`, `""" ... """`, `''' ... '''`).
  List<TodoCommentMatch> matchText(String text, {int maxMatches = 1000}) {
    if (text.isEmpty || !quickRegExp.hasMatch(text)) return const [];
    if (!hasBlockCommentDelimiter(text)) {
      return _matchTextWithoutBlocks(text, maxMatches: maxMatches);
    }
    final results = <TodoCommentMatch>[];
    _BlockCommentKind? block;
    var line = 0;
    var start = 0;
    while (start <= text.length) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      var lineEnd = end;
      if (lineEnd > start && text.codeUnitAt(lineEnd - 1) == 0x0D) lineEnd--;
      final length = lineEnd - start;
      if (length > 0 && length <= maxLineLength) {
        final lineText = text.substring(start, lineEnd);
        final (found, nextBlock) = _scanLine(lineText, line, block);
        block = nextBlock;
        if (found.isNotEmpty) {
          for (final item in found) {
            results.add(item);
            if (results.length >= maxMatches) return results;
          }
        }
      } else if (length > maxLineLength) {
        // Do not carry speculative block state past minified lines.
        block = null;
      }
      if (end == text.length) break;
      start = end + 1;
      line++;
    }
    return results;
  }

  /// Fast path for documents without multiline block delimiters: jump directly
  /// to lines containing a candidate tag instead of slicing and scanning every
  /// line of the file.
  List<TodoCommentMatch> _matchTextWithoutBlocks(
    String text, {
    required int maxMatches,
  }) {
    final results = <TodoCommentMatch>[];
    var lastLineStart = -1;
    var countedPos = 0;
    var countedLine = 0;
    for (final hit in quickRegExp.allMatches(text)) {
      final hitStart = hit.start;
      var lineStart = hitStart == 0
          ? 0
          : text.lastIndexOf('\n', hitStart - 1) + 1;
      if (lineStart == lastLineStart) continue;
      lastLineStart = lineStart;

      while (countedPos < lineStart) {
        final nl = text.indexOf('\n', countedPos);
        if (nl < 0 || nl >= lineStart) break;
        countedLine++;
        countedPos = nl + 1;
      }
      var end = text.indexOf('\n', lineStart);
      if (end < 0) end = text.length;
      var lineEnd = end;
      if (lineEnd > lineStart && text.codeUnitAt(lineEnd - 1) == 0x0D) {
        lineEnd--;
      }
      final length = lineEnd - lineStart;
      if (length <= 0 || length > maxLineLength) continue;
      final lineText = text.substring(lineStart, lineEnd);
      final (found, _) = _scanLine(lineText, countedLine, null);
      for (final item in found) {
        results.add(item);
        if (results.length >= maxMatches) return results;
      }
    }
    return results;
  }

  /// Matches comment tags in [snapshot] with exact UTF-16 document offsets for
  /// editor decorations.
  List<TodoSnapshotMatch> matchSnapshot(
    DocumentSnapshot snapshot, {
    int maxMatches = 1000,
  }) {
    final text = snapshot.text;
    if (text.isEmpty || !quickRegExp.hasMatch(text)) return const [];
    if (!hasBlockCommentDelimiter(text)) {
      return _matchSnapshotWithoutBlocks(snapshot, maxMatches: maxMatches);
    }
    final results = <TodoSnapshotMatch>[];
    _BlockCommentKind? block;
    final lineCount = snapshot.lineCount;
    for (var i = 0; i < lineCount; i++) {
      final lineStart = snapshot.lineStarts[i];
      final lineEnd = snapshot.contentEnds[i];
      final length = lineEnd - lineStart;
      if (length <= 0) continue;
      if (length > maxLineLength) {
        block = null;
        continue;
      }
      final lineText = text.substring(lineStart, lineEnd);
      final (found, nextBlock) = _scanLine(lineText, i, block);
      block = nextBlock;
      for (final item in found) {
        results.add(
          TodoSnapshotMatch(
            match: item,
            startOffset: lineStart + item.tagStart,
            endOffset: lineStart + item.tagEnd,
          ),
        );
        if (results.length >= maxMatches) return results;
      }
    }
    return results;
  }

  List<TodoSnapshotMatch> _matchSnapshotWithoutBlocks(
    DocumentSnapshot snapshot, {
    required int maxMatches,
  }) {
    final text = snapshot.text;
    final lineStarts = snapshot.lineStarts;
    final contentEnds = snapshot.contentEnds;
    final lineCount = snapshot.lineCount;
    final results = <TodoSnapshotMatch>[];
    var lastLine = -1;
    var lowHint = 0;
    for (final hit in quickRegExp.allMatches(text)) {
      final offset = hit.start;
      var low = lowHint;
      var high = lineCount - 1;
      while (low < high) {
        final mid = (low + high + 1) >> 1;
        if (lineStarts[mid] <= offset) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      lowHint = low;
      if (low == lastLine) continue;
      lastLine = low;
      final lineStart = lineStarts[low];
      final lineEnd = contentEnds[low];
      final length = lineEnd - lineStart;
      if (length <= 0 || length > maxLineLength) continue;
      final lineText = text.substring(lineStart, lineEnd);
      final (found, _) = _scanLine(lineText, low, null);
      for (final item in found) {
        results.add(
          TodoSnapshotMatch(
            match: item,
            startOffset: lineStart + item.tagStart,
            endOffset: lineStart + item.tagEnd,
          ),
        );
        if (results.length >= maxMatches) return results;
      }
    }
    return results;
  }

  (List<TodoCommentMatch>, _BlockCommentKind?) _scanLine(
    String lineText,
    int line,
    _BlockCommentKind? block,
  ) {
    final len = lineText.length;
    List<TodoCommentMatch>? matches;
    var i = 0;

    void checkCommentBody(
      int bodyStart,
      int bodyEnd, {
      bool requireDelimiterForLeadingDash = false,
    }) {
      final match = _matchAtCommentStart(
        lineText,
        line,
        bodyStart,
        bodyEnd,
        requireDelimiter: requireDelimiterForLeadingDash,
      );
      if (match != null) (matches ??= []).add(match);
    }

    // Continue an active block comment from a previous line.
    if (block != null) {
      final closeIdx = _findBlockClose(lineText, 0, block);
      final bodyEnd = closeIdx < 0 ? len : closeIdx;
      var bodyStart = _skipSpaces(lineText, 0, bodyEnd);
      if (block == _BlockCommentKind.slashStar) {
        while (bodyStart < bodyEnd && lineText.codeUnitAt(bodyStart) == 0x2A) {
          bodyStart++;
        }
      }
      checkCommentBody(bodyStart, bodyEnd);
      if (closeIdx < 0) return (matches ?? const [], block);
      i = closeIdx + _blockCloseLength(block);
      block = null;
    }

    // Check leading-line comment markers before scanning code.
    final leading = _skipSpaces(lineText, i, len);
    if (i == 0 && leading < len) {
      final ch = lineText.codeUnitAt(leading);
      // Block comment continuation line (` * TODO: ...`) when scanned
      // standalone without multiline context (e.g. from search results).
      if (ch == 0x2A /* * */ ) {
        var after = leading;
        while (after < len && lineText.codeUnitAt(after) == 0x2A) {
          after++;
        }
        // Avoid matching `*/` closing token or `*ptr` pointer dereference.
        final isClose = after < len && lineText.codeUnitAt(after) == 0x2F;
        if (!isClose &&
            (after == len || _isSpace(lineText.codeUnitAt(after)))) {
          final closeIdx = lineText.indexOf('*/', after);
          final bodyEnd = closeIdx < 0 ? len : closeIdx;
          checkCommentBody(after, bodyEnd);
          return (matches ?? const [], null);
        }
      }
      // `;` (INI / Lisp / Assembly) and `%` (LaTeX / MATLAB / Erlang):
      // only recognized at start of line to avoid C/JS/Dart `;` or `%`.
      if (ch == 0x3B /* ; */ || ch == 0x25 /* % */ ) {
        var after = leading;
        while (after < len && lineText.codeUnitAt(after) == ch) {
          after++;
        }
        checkCommentBody(after, len);
        return (matches ?? const [], null);
      }
    }

    while (i < len) {
      final ch = lineText.codeUnitAt(i);

      // Triple-quoted strings / Python docstrings (`"""` / `'''`).
      if ((ch == 0x22 || ch == 0x27) &&
          i + 2 < len &&
          lineText.codeUnitAt(i + 1) == ch &&
          lineText.codeUnitAt(i + 2) == ch) {
        final kind = ch == 0x22
            ? _BlockCommentKind.tripleDouble
            : _BlockCommentKind.tripleSingle;
        final closeIdx = _findBlockClose(lineText, i + 3, kind);
        if (closeIdx < 0) {
          checkCommentBody(i + 3, len);
          return (matches ?? const [], kind);
        }
        checkCommentBody(i + 3, closeIdx);
        i = closeIdx + 3;
        continue;
      }

      // Skip single-line string literals (`"..."`, `'...'`, `` `...` ``) when
      // a closing quote exists on this line (avoids Rust `'a` lifetimes
      // swallowing trailing comments).
      if (ch == 0x22 || ch == 0x27 || ch == 0x60) {
        final close = _findStringEnd(lineText, i, ch);
        if (close >= 0) {
          i = close + 1;
          continue;
        }
        i++;
        continue;
      }

      // `//` line comment (skip `://` URLs).
      if (ch == 0x2F /* / */ &&
          i + 1 < len &&
          lineText.codeUnitAt(i + 1) == 0x2F) {
        if (i > 0 && lineText.codeUnitAt(i - 1) == 0x3A /* : */ ) {
          i += 2;
          continue;
        }
        var after = i + 2;
        while (after < len && lineText.codeUnitAt(after) == 0x2F) {
          after++;
        }
        checkCommentBody(after, len);
        return (matches ?? const [], null);
      }

      // `/*` block comment.
      if (ch == 0x2F /* / */ &&
          i + 1 < len &&
          lineText.codeUnitAt(i + 1) == 0x2A) {
        var after = i + 2;
        while (after < len && lineText.codeUnitAt(after) == 0x2A) {
          after++;
        }
        final closeIdx = lineText.indexOf('*/', i + 2);
        if (closeIdx < 0) {
          checkCommentBody(after, len);
          return (matches ?? const [], _BlockCommentKind.slashStar);
        }
        final bodyEnd = closeIdx;
        if (after <= bodyEnd) checkCommentBody(after, bodyEnd);
        i = closeIdx + 2;
        continue;
      }

      // `<!--` HTML / XML / Markdown comment.
      if (ch == 0x3C /* < */ && i + 3 < len && lineText.startsWith('<!--', i)) {
        var after = i + 4;
        while (after < len && lineText.codeUnitAt(after) == 0x2D) {
          after++;
        }
        final closeIdx = lineText.indexOf('-->', after);
        if (closeIdx < 0) {
          checkCommentBody(after, len);
          return (matches ?? const [], _BlockCommentKind.html);
        }
        checkCommentBody(after, closeIdx);
        i = closeIdx + 3;
        continue;
      }

      // `#` comment (Python / Shell / YAML / Ruby / Makefile).
      // Must be at start of line or preceded by whitespace (avoids URL
      // fragments, CSS selectors, C preprocessor `foo#bar`).
      if (ch == 0x23 /* # */ &&
          (i == 0 || _isSpace(lineText.codeUnitAt(i - 1)))) {
        var after = i + 1;
        while (after < len && lineText.codeUnitAt(after) == 0x23) {
          after++;
        }
        checkCommentBody(after, len);
        return (matches ?? const [], null);
      }

      // `--` comment (SQL / Lua / Haskell).
      // Require start of line or whitespace before `--`; if no space follows
      // `--` (e.g. `--todo` decrement), require an explicit delimiter (`:`).
      if (ch == 0x2D /* - */ &&
          i + 1 < len &&
          lineText.codeUnitAt(i + 1) == 0x2D &&
          (i == 0 || _isSpace(lineText.codeUnitAt(i - 1)))) {
        var after = i + 2;
        while (after < len && lineText.codeUnitAt(after) == 0x2D) {
          after++;
        }
        final hasSpace = after < len && _isSpace(lineText.codeUnitAt(after));
        checkCommentBody(after, len, requireDelimiterForLeadingDash: !hasSpace);
        return (matches ?? const [], null);
      }

      i++;
    }

    return (matches ?? const [], null);
  }

  TodoCommentMatch? _matchAtCommentStart(
    String lineText,
    int line,
    int bodyStart,
    int bodyEnd, {
    bool requireDelimiter = false,
  }) {
    final pos = _skipSpaces(lineText, bodyStart, bodyEnd);
    if (pos >= bodyEnd) return null;

    for (var t = 0; t < _orderedTags.length; t++) {
      final canonical = _orderedTags[t];
      final lower = _orderedLower[t];
      final tagLen = canonical.length;
      if (pos + tagLen > bodyEnd) continue;

      // Case-insensitive prefix check without allocating a substring first.
      var matched = true;
      var exactCase = true;
      for (var k = 0; k < tagLen; k++) {
        final actual = lineText.codeUnitAt(pos + k);
        final canonUnit = canonical.codeUnitAt(k);
        if (actual == canonUnit) continue;
        final lowerUnit = lower.codeUnitAt(k);
        if (actual == lowerUnit) {
          exactCase = false;
          continue;
        }
        matched = false;
        break;
      }
      if (!matched) continue;

      final tagEnd = pos + tagLen;
      // Right boundary: must not be part of a longer identifier (e.g. TODO_LIST).
      if (tagEnd < bodyEnd && _isIdentifierChar(lineText.codeUnitAt(tagEnd))) {
        continue;
      }

      // Optional owner annotation: `TODO(alice)` or `FIXME (bob)`.
      var cursor = tagEnd;
      var owner = '';
      final afterTagSpaces = _skipSpaces(lineText, cursor, bodyEnd);
      if (afterTagSpaces < bodyEnd &&
          lineText.codeUnitAt(afterTagSpaces) == 0x28 /* ( */ ) {
        final closeParen = lineText.indexOf(')', afterTagSpaces + 1);
        if (closeParen > afterTagSpaces &&
            closeParen < bodyEnd &&
            closeParen - afterTagSpaces <= 48) {
          owner = lineText.substring(afterTagSpaces, closeParen + 1);
          cursor = closeParen + 1;
        }
      }

      final afterMeta = _skipSpaces(lineText, cursor, bodyEnd);
      final hasColon =
          afterMeta < bodyEnd &&
          (lineText.codeUnitAt(afterMeta) == 0x3A /* : */ ||
              lineText.codeUnitAt(afterMeta) == 0xFF1A /* ： */ );

      // Lowercase / mixed-case tags require an explicit `:` to avoid matching
      // normal English prose like `// Note that this returns null`.
      if ((!exactCase || requireDelimiter) && !hasColon) {
        continue;
      }

      // Exact-case tags still require a clean separator after the tag/owner
      // (colon, dash, whitespace, or end of comment).
      if (!hasColon && cursor < bodyEnd) {
        final next = lineText.codeUnitAt(cursor);
        final isSep =
            _isSpace(next) ||
            next == 0x2D /* - */ ||
            next == 0x2013 /* – */ ||
            next == 0x2014 /* — */;
        if (!isSep) continue;
      }

      var msgStart = hasColon ? afterMeta + 1 : afterMeta;
      // Strip optional leading dash separator after tag (e.g. `TODO - fix`).
      if (!hasColon && msgStart < bodyEnd) {
        final ch = lineText.codeUnitAt(msgStart);
        if (ch == 0x2D || ch == 0x2013 || ch == 0x2014) {
          final afterDash = msgStart + 1;
          if (afterDash == bodyEnd ||
              _isSpace(lineText.codeUnitAt(afterDash))) {
            msgStart = afterDash;
          }
        }
      }
      final body = lineText.substring(msgStart, bodyEnd).trim();
      final text = owner.isEmpty
          ? body
          : body.isEmpty
          ? owner
          : '$owner $body';

      return TodoCommentMatch(
        tag: canonical,
        line: line,
        tagStart: pos,
        tagEnd: tagEnd,
        text: text,
        lineText: lineText,
      );
    }

    return null;
  }

  static int _findBlockClose(
    String lineText,
    int from,
    _BlockCommentKind kind,
  ) => switch (kind) {
    _BlockCommentKind.slashStar => lineText.indexOf('*/', from),
    _BlockCommentKind.html => lineText.indexOf('-->', from),
    _BlockCommentKind.tripleDouble => lineText.indexOf('"""', from),
    _BlockCommentKind.tripleSingle => lineText.indexOf("'''", from),
  };

  static int _blockCloseLength(_BlockCommentKind kind) => switch (kind) {
    _BlockCommentKind.slashStar => 2,
    _BlockCommentKind.html => 3,
    _BlockCommentKind.tripleDouble => 3,
    _BlockCommentKind.tripleSingle => 3,
  };

  static int _findStringEnd(String text, int start, int quote) {
    var i = start + 1;
    while (i < text.length) {
      final ch = text.codeUnitAt(i);
      if (ch == 0x5C /* \ */ ) {
        i += 2;
        continue;
      }
      if (ch == quote) return i;
      i++;
    }
    return -1;
  }

  static int _skipSpaces(String text, int start, int end) {
    var i = start;
    while (i < end && _isSpace(text.codeUnitAt(i))) {
      i++;
    }
    return i;
  }

  static bool _isSpace(int unit) => unit == 0x20 || unit == 0x09;

  static bool _isIdentifierChar(int unit) =>
      (unit >= 0x30 && unit <= 0x39) || // 0-9
      (unit >= 0x41 && unit <= 0x5A) || // A-Z
      (unit >= 0x61 && unit <= 0x7A) || // a-z
      unit == 0x5F; // _

  static String _caseInsensitiveAscii(String tag) {
    final buffer = StringBuffer();
    for (var i = 0; i < tag.length; i++) {
      final ch = tag[i];
      final upper = ch.toUpperCase();
      final lower = ch.toLowerCase();
      if (upper != lower) {
        buffer.write('[$upper$lower]');
      } else {
        buffer.write(RegExp.escape(ch));
      }
    }
    return buffer.toString();
  }
}
