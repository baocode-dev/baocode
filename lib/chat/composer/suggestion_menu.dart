import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../ide/ide_hover.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/material_file_icons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import 'composer_mock_data.dart';

/// A ranked suggestion with the indexes of the query characters it matched.
class SuggestionMatch {
  const SuggestionMatch(this.suggestion, this.matched);

  final Suggestion suggestion;
  final List<int> matched;
}

List<SuggestionMatch> rankSuggestions(List<Suggestion> source, String query) {
  final scored = <(SuggestionMatch, int)>[];
  for (final suggestion in source) {
    final match = fuzzyMatch(suggestion.label, query);
    if (match != null) {
      scored.add((SuggestionMatch(suggestion, match.indexes), match.score));
    }
  }
  if (query.isNotEmpty) scored.sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (match, _) in scored) match];
}

/// [source] (in groups, see [Suggestion.group]) that match [query]: the
/// groups in their order, each's best matches first.
List<SuggestionMatch> rankGroupedSuggestions(
  List<Suggestion> source,
  String query,
) {
  final groups = <String?, List<Suggestion>>{};
  for (final suggestion in source) {
    (groups[suggestion.group] ??= []).add(suggestion);
  }
  return [for (final group in groups.values) ...rankSuggestions(group, query)];
}

/// Shortens a file or folder [path] to fit within [maxWidth], keeping the
/// distinguishing trailing segments (and the first segment when room allows)
/// with `…` in place of what was dropped.
({String text, bool truncated}) elideMiddlePath(
  String path, {
  required double maxWidth,
  required TextStyle style,
  required TextDirection textDirection,
  required TextScaler textScaler,
}) {
  if (path.isEmpty || !maxWidth.isFinite) {
    return (text: path, truncated: false);
  }
  if (maxWidth <= 0) return (text: '…', truncated: true);

  double measure(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  if (measure(path) <= maxWidth) return (text: path, truncated: false);

  final sep = path.contains('/')
      ? '/'
      : path.contains(r'\')
      ? r'\'
      : null;

  if (sep != null) {
    final segments = path.split(sep);
    // Keep the leading segment and as many trailing segments as fit so both
    // the top folder (or workspace root) and immediate parents stay clear.
    if (segments.length >= 3) {
      final first = segments.first;
      for (var i = 2; i < segments.length; i++) {
        final candidate = '$first$sep…$sep${segments.sublist(i).join(sep)}';
        if (measure(candidate) <= maxWidth) {
          return (text: candidate, truncated: true);
        }
      }
    }
    // If `first/…/last` still does not fit (or there are only two segments),
    // drop leading segments and keep as many trailing segments as fit.
    for (var i = 1; i < segments.length; i++) {
      final candidate = '…$sep${segments.sublist(i).join(sep)}';
      if (measure(candidate) <= maxWidth) {
        return (text: candidate, truncated: true);
      }
    }
  }

  // Last resort: keep as many trailing characters as fit after `…`.
  final chars = path.characters.toList(growable: false);
  var low = 1;
  var high = chars.length;
  var best = '…';
  while (low <= high) {
    final mid = (low + high) >> 1;
    final candidate = '…${chars.sublist(mid).join()}';
    if (measure(candidate) <= maxWidth) {
      best = candidate;
      high = mid - 1;
    } else {
      low = mid + 1;
    }
  }
  return (text: best, truncated: true);
}

/// Keyboard-driven popup for @mentions and /commands. The composer owns the
/// highlighted index; this widget only renders and reports pointer input.
///
/// Suggestions with a [Suggestion.group] are listed under its heading (a
/// conversation's project folder), where it changes: the headings are not
/// for picking, so the arrows go from suggestion to suggestion over them.
class SuggestionMenu extends StatefulWidget {
  const SuggestionMenu({
    super.key,
    required this.title,
    required this.matches,
    required this.highlighted,
    required this.onHighlight,
    required this.onSelect,
    this.width,
    this.maxWidth = defaultMaxWidth,
  });

  final String title;
  final List<SuggestionMatch> matches;
  final int highlighted;
  final ValueChanged<int> onHighlight;
  final ValueChanged<int> onSelect;

  /// Explicit width when the caller already measured it (e.g. so the anchor
  /// can clamp horizontally against the same width). When omitted, the menu
  /// measures its own content within [[minWidth], [maxWidth]].
  final double? width;

  /// Upper bound for content-fitted width.
  final double maxWidth;

  static const minWidth = 360.0;
  static const defaultMaxWidth = 600.0;
  static const _rowHeight = 30.0;
  static const _headingHeight = 26.0;
  static const _maxVisibleRows = 8;

  // Horizontal chrome outside text: border (2) + list padding (8) + row
  // padding (12) + leading icon & gap (24) + return icon & gap (18) + slack.
  static const _rowChrome = 66.0;
  static const _detailGap = 8.0;
  static const _headingChrome = 48.0;
  static const _titleChrome = 24.0;

  /// Computes the popup width needed to fit [title] and [matches], clamped to
  /// `[min(minWidth, maxWidth), maxWidth]`.
  static double measureWidth({
    required BuildContext context,
    required String title,
    required List<SuggestionMatch> matches,
    double maxWidth = defaultMaxWidth,
  }) {
    final ceiling = math.max(0.0, maxWidth);
    final floor = math.min(minWidth, ceiling);
    if (matches.isEmpty || ceiling <= floor) return floor;

    final base = DefaultTextStyle.of(context).style;
    final textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final textScaler = MediaQuery.textScalerOf(context);
    final titleStyle = base.copyWith(fontSize: 11, fontWeight: FontWeight.w500);
    final headingStyle = base.copyWith(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
    );
    // Measure labels at w600 (matched glyph weight) so highlighted matches do
    // not cause unexpected truncation or width changes.
    final labelStyle = base.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
    );
    final detailStyle = base.copyWith(fontSize: 11.5);

    double textWidth(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        maxLines: 1,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout();
      final w = painter.width;
      painter.dispose();
      return w;
    }

    var needed = math.max(floor, textWidth(title, titleStyle) + _titleChrome);
    if (needed >= ceiling) return ceiling;

    String? group;
    for (final match in matches) {
      final suggestion = match.suggestion;
      if (suggestion.group != null && suggestion.group != group) {
        group = suggestion.group;
        final headingWidth = textWidth(group!, headingStyle) + _headingChrome;
        if (headingWidth > needed) {
          needed = headingWidth;
          if (needed >= ceiling) return ceiling;
        }
      }
      final labelText = suggestion.kind == SuggestionKind.command
          ? '/${suggestion.label}'
          : suggestion.label;
      var rowWidth = _rowChrome + textWidth(labelText, labelStyle);
      if (suggestion.detail.isNotEmpty) {
        rowWidth += _detailGap + textWidth(suggestion.detail, detailStyle);
      }
      if (rowWidth > needed) {
        needed = rowWidth;
        if (needed >= ceiling) return ceiling;
      }
    }
    return needed.ceilToDouble().clamp(floor, ceiling);
  }

  @override
  State<SuggestionMenu> createState() => _SuggestionMenuState();
}

class _SuggestionMenuState extends State<SuggestionMenu> {
  final ScrollController _scrollController = ScrollController();

  List<SuggestionMatch>? _measuredMatches;
  String? _measuredTitle;
  double? _measuredMaxWidth;
  TextScaler? _measuredScaler;
  double? _measuredWidth;

  @override
  void didUpdateWidget(SuggestionMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlighted != widget.highlighted) _revealHighlighted();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  double _resolvedWidth(BuildContext context) {
    if (widget.width case final width?) return width;
    final scaler = MediaQuery.textScalerOf(context);
    if (_measuredWidth != null &&
        identical(_measuredMatches, widget.matches) &&
        _measuredTitle == widget.title &&
        _measuredMaxWidth == widget.maxWidth &&
        _measuredScaler == scaler) {
      return _measuredWidth!;
    }
    final width = SuggestionMenu.measureWidth(
      context: context,
      title: widget.title,
      matches: widget.matches,
      maxWidth: widget.maxWidth,
    );
    _measuredMatches = widget.matches;
    _measuredTitle = widget.title;
    _measuredMaxWidth = widget.maxWidth;
    _measuredScaler = scaler;
    return _measuredWidth = width;
  }

  /// The rows: each suggestion, by its index, after the heading of its
  /// group where that changes.
  List<({int index, String? heading})> get _entries {
    final entries = <({int index, String? heading})>[];
    String? group;
    for (final (index, match) in widget.matches.indexed) {
      final next = match.suggestion.group;
      if (next != null && next != group) {
        entries.add((index: index, heading: next));
      }
      group = next;
      entries.add((index: index, heading: null));
    }
    return entries;
  }

  static double _heightOf(({int index, String? heading}) entry) =>
      entry.heading == null
      ? SuggestionMenu._rowHeight
      : SuggestionMenu._headingHeight;

  void _revealHighlighted() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    var top = 0.0;
    for (final entry in _entries) {
      if (entry.heading == null && entry.index == widget.highlighted) break;
      top += _heightOf(entry);
    }
    // The first of a group shows with its heading.
    final heading = _entries.any(
      (e) => e.heading != null && e.index == widget.highlighted,
    );
    final bottom = top + SuggestionMenu._rowHeight;
    if (heading) top -= SuggestionMenu._headingHeight;
    if (top < position.pixels) {
      _scrollController.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scrollController.jumpTo(bottom - position.viewportDimension);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final height = entries.isEmpty
        ? SuggestionMenu._rowHeight
        : entries.fold(0.0, (sum, entry) => sum + _heightOf(entry));
    final colors = themeColors;
    final menuWidth = _resolvedWidth(context);
    // The editor's suggest widget, as the chat input's completions upstream.
    return Material(
      type: MaterialType.transparency,
      child: OpticalDialogSurface.wrap(
        width: menuWidth,
        borderRadius: BorderRadius.circular(10),
        blurSigma: 18,
        showTopAura: false,
        fallback: (child) => Container(
          width: menuWidth,
          decoration: BoxDecoration(
            color: colors['editorSuggestWidget.background'],
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors['editorSuggestWidget.border']),
            boxShadow: [
              BoxShadow(
                color: colors['widget.shadow'],
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 3),
              child: Text(
                widget.title,
                style: TextStyle(
                  color: AppColors.textFaint,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            // Up to its natural height, less when the window has no room
            // (the floating layer caps it).
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight:
                      height.clamp(
                        0,
                        SuggestionMenu._maxVisibleRows *
                            SuggestionMenu._rowHeight,
                      ) +
                      8,
                ),
                child: widget.matches.isEmpty
                    ? Center(
                        child: Text(
                          context.l10n.composerNoResults,
                          style: TextStyle(
                            color: AppColors.textFaint,
                            fontSize: 12.5,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                        itemExtentBuilder: (index, _) => index < entries.length
                            ? _heightOf(entries[index])
                            : null,
                        itemCount: entries.length,
                        itemBuilder: (context, at) {
                          final (:index, :heading) = entries[at];
                          if (heading != null) return _GroupHeading(heading);
                          return _SuggestionRow(
                            match: widget.matches[index],
                            highlighted: index == widget.highlighted,
                            onHover: () => widget.onHighlight(index),
                            onTap: () => widget.onSelect(index),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    required this.match,
    required this.highlighted,
    required this.onHover,
    required this.onTap,
  });

  final SuggestionMatch match;
  final bool highlighted;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final suggestion = match.suggestion;
    final isCommand = suggestion.kind == SuggestionKind.command;
    final isPath =
        suggestion.kind == SuggestionKind.file ||
        suggestion.kind == SuggestionKind.folder;
    final colors = themeColors;
    final outline = highlighted
        ? colors.get('editorSuggestWidget.focusOutline')
        : null;
    final labelSpan = _highlightedLabel(
      isCommand ? '/${suggestion.label}' : suggestion.label,
      isCommand ? 1 : 0,
    );
    final label = Text.rich(
      labelSpan,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final detailStyle = TextStyle(color: AppColors.textFaint, fontSize: 11.5);
    final baseStyle = DefaultTextStyle.of(context).style;
    final textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final textScaler = MediaQuery.textScalerOf(context);
    // The editor keeps the focus while the arrows move the highlight: the
    // row says it is the one Enter takes.
    // IdeHover sits outside `Semantics(excludeSemantics: true)` so its
    // OverlayPortal anchor stays in the semantics tree when the tooltip opens.
    return LayoutBuilder(
      builder: (context, constraints) {
        final icon = SizedBox(
          width: 18,
          child: switch (suggestion.kind) {
            SuggestionKind.file => FileIcon(suggestion.label, size: 15),
            SuggestionKind.folder => FolderIcon(suggestion.label, size: 15),
            _ => Icon(
              suggestion.kind == SuggestionKind.session
                  ? Icons.chat_bubble_outline_rounded
                  : suggestion.kind == SuggestionKind.member
                  ? Icons.alternate_email_rounded
                  : suggestion.icon,
              size: 14,
              color: highlighted
                  ? colors['editorSuggestWidget.selectedIconForeground']
                  : AppColors.textMuted,
            ),
          },
        );

        // Inner width after Container's horizontal padding (6 + 6) and fixed
        // row slots: leading icon + gap (24), return icon + gap (18).
        final fixedWidth = 12.0 + 18.0 + 6.0 + (highlighted ? 18.0 : 0.0);
        final contentRoom = math.max(0.0, constraints.maxWidth - fixedWidth);

        var showFullPathHover = false;
        late final List<Widget> middle;
        if (suggestion.detail.isEmpty) {
          if (isPath) {
            final labelWidth = _measureSpanWidth(
              labelSpan,
              baseStyle,
              textDirection,
              textScaler,
            );
            showFullPathHover = labelWidth > contentRoom;
          }
          middle = [Expanded(child: label)];
        } else {
          final maxLabelWidth = math.min(
            contentRoom,
            math.max(80.0, contentRoom * 0.65),
          );
          final rawLabelWidth = _measureSpanWidth(
            labelSpan,
            baseStyle,
            textDirection,
            textScaler,
          );
          final labelTruncated = rawLabelWidth > maxLabelWidth;
          final effectiveLabelWidth = math.min(rawLabelWidth, maxLabelWidth);
          final detailRoom = math.max(
            0.0,
            contentRoom - effectiveLabelWidth - SuggestionMenu._detailGap,
          );
          var detailText = suggestion.detail;
          if (isPath) {
            final elided = elideMiddlePath(
              suggestion.detail,
              maxWidth: detailRoom,
              style: baseStyle.merge(detailStyle),
              textDirection: textDirection,
              textScaler: textScaler,
            );
            detailText = elided.text;
            showFullPathHover = labelTruncated || elided.truncated;
          }
          middle = [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth),
              child: label,
            ),
            const SizedBox(width: SuggestionMenu._detailGap),
            Expanded(
              child: Text(
                detailText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: detailStyle,
              ),
            ),
          ];
        }

        final style = ThemeSurfaceStyle.current;
        final rowRadius = BorderRadius.circular(style != null ? 6 : 5);
        final rowContent = Row(
          children: [
            icon,
            const SizedBox(width: 6),
            ...middle,
            // An icon rather than '↵': no bundled font has that glyph,
            // and on the web the fallback font is fetched on first use.
            if (highlighted) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.keyboard_return_rounded,
                size: 12,
                color: AppColors.textFaint,
              ),
            ],
          ],
        );

        final row = Semantics(
          button: true,
          selected: highlighted,
          excludeSemantics: true,
          label: [
            isCommand ? '/${suggestion.label}' : suggestion.label,
            if (suggestion.detail.isNotEmpty) suggestion.detail,
            ?suggestion.group,
          ].join(', '),
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (_) {
              if (!highlighted) onHover();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: style != null
                  ? OpticalHoverRim(
                      scale: SpecularScale.compact,
                      borderRadius: rowRadius,
                      selected: highlighted,
                      showLeftSelectionArc: highlighted,
                      showLeftSelectionGlow: highlighted,
                      enabled: !colors.highContrast,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 110),
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                          gradient: highlighted
                              ? LinearGradient(
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                  colors: [
                                    style.selectedFillStart,
                                    style.selectedFillEnd,
                                  ],
                                )
                              : null,
                          borderRadius: rowRadius,
                        ),
                        child: rowContent,
                      ),
                    )
                  : Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        color: highlighted
                            ? colors['editorSuggestWidget.selectedBackground']
                            : Colors.transparent,
                        borderRadius: rowRadius,
                      ),
                      foregroundDecoration: outline == null
                          ? null
                          : BoxDecoration(
                              border: Border.all(color: outline),
                              borderRadius: rowRadius,
                            ),
                      child: rowContent,
                    ),
            ),
          ),
        );
        if (!showFullPathHover) return row;
        return IdeHover(
          message: suggestion.value,
          excludeFromSemantics: true,
          child: row,
        );
      },
    );
  }

  static double _measureSpanWidth(
    TextSpan span,
    TextStyle baseStyle,
    TextDirection textDirection,
    TextScaler textScaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(style: baseStyle, children: [span]),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  TextSpan _highlightedLabel(String label, int offset) {
    final hits = {for (final index in match.matched) index + offset};
    final colors = themeColors;
    return TextSpan(
      style: TextStyle(
        color:
            colors[highlighted
                ? 'editorSuggestWidget.selectedForeground'
                : 'editorSuggestWidget.foreground'],
        fontSize: 12.5,
      ),
      children: [
        for (var i = 0; i < label.length; i++)
          TextSpan(
            text: label[i],
            style: hits.contains(i)
                ? TextStyle(
                    color:
                        colors[highlighted
                            ? 'editorSuggestWidget.focusHighlightForeground'
                            : 'editorSuggestWidget.highlightForeground'],
                    fontWeight: FontWeight.w600,
                  )
                : null,
          ),
      ],
    );
  }
}

/// Over a group's suggestions: its project's folder.
class _GroupHeading extends StatelessWidget {
  const _GroupHeading(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
      child: Row(
        children: [
          SizedBox(width: 18, child: FolderIcon(name, size: 14)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.textFaint,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
