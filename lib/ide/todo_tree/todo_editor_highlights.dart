import 'package:bao_editor/monaco/flutter/document_snapshot.dart';
import 'package:bao_editor/monaco/flutter/editor_decorations.dart';
import 'package:flutter/painting.dart';

import 'todo_tag.dart';

/// Builds inline [EditorDecoration]s for comment tags in [snapshot].
///
/// Uses a low-saturation tinted rounded pill background and high-contrast
/// foreground text without altering font weight or glyph metrics, avoiding
/// horizontal layout jitter across platforms and themes.
List<EditorDecoration> todoDecorationsForSnapshot(
  DocumentSnapshot snapshot, {
  required List<String> tags,
  required bool isDark,
  int maxDecorations = 1000,
}) {
  final matcher = TodoCommentMatcher(tags);
  return _buildDecorations(
    snapshot,
    matcher,
    isDark: isDark,
    maxDecorations: maxDecorations,
  );
}

List<EditorDecoration> _buildDecorations(
  DocumentSnapshot snapshot,
  TodoCommentMatcher matcher, {
  required bool isDark,
  int maxDecorations = 1000,
}) {
  final matches = matcher.matchSnapshot(snapshot, maxMatches: maxDecorations);
  if (matches.isEmpty) return const [];
  final styleCache = <String, (TodoTagStyle, TextStyle)>{};
  return [
    for (final entry in matches)
      () {
        final (colors, textStyle) = styleCache.putIfAbsent(entry.match.tag, () {
          final colors = todoTagStyleFor(entry.match.tag, isDark: isDark);
          return (colors, TextStyle(color: colors.foreground));
        });
        return EditorDecoration(
          start: entry.startOffset,
          end: entry.endOffset,
          backgroundColor: colors.background,
          borderRadius: 3,
          textStyle: textStyle,
          overviewRulerColor: colors.ruler,
          overviewRulerLane: OverviewRulerLane.right,
        );
      }(),
  ];
}

/// Per-editor O(1) cache for Todo comment tag decorations keyed by snapshot
/// identity, configured tag list, and theme brightness.
///
/// Recomputes only when the text snapshot, tag list, or light/dark theme
/// actually changes—never on cursor movement or scroll frames.
class TodoEditorHighlightCache {
  DocumentSnapshot? _snapshot;
  List<String>? _rawTags;
  String? _tagsKey;
  bool? _isDark;
  TodoCommentMatcher? _matcher;
  List<EditorDecoration> _decorations = const [];

  List<EditorDecoration> decorationsFor(
    DocumentSnapshot snapshot, {
    required List<String> tags,
    required bool isDark,
  }) {
    if (identical(_snapshot, snapshot) &&
        identical(_rawTags, tags) &&
        _isDark == isDark) {
      return _decorations;
    }
    final normalized = normalizeTodoTags(tags);
    final tagsKey = normalized.join('\u0000');
    if (identical(_snapshot, snapshot) &&
        _tagsKey == tagsKey &&
        _isDark == isDark) {
      _rawTags = tags;
      return _decorations;
    }
    if (_tagsKey != tagsKey || _matcher == null) {
      _matcher = TodoCommentMatcher(normalized);
    }
    _snapshot = snapshot;
    _rawTags = tags;
    _tagsKey = tagsKey;
    _isDark = isDark;
    _decorations = _buildDecorations(snapshot, _matcher!, isDark: isDark);
    return _decorations;
  }

  void clear() {
    _snapshot = null;
    _rawTags = null;
    _tagsKey = null;
    _isDark = null;
    _matcher = null;
    _decorations = const [];
  }
}
