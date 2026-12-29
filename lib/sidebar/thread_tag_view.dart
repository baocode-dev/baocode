import 'package:flutter/material.dart';

import '../icons/project_icon_view.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/thread_tag.dart';

/// Resolves [colorId] (from [ThreadTag.palette]) against the active color
/// theme, falling back to muted ink when null or unavailable.
Color threadTagColor(String? colorId) => switch (colorId) {
  final id? => codiconColor(id) ?? AppColors.textMuted,
  null => AppColors.textMuted,
};

/// Human-readable color name for [colorId] in [l10n]'s language.
String threadTagColorName(String? colorId, AppLocalizations l10n) =>
    switch (colorId) {
      'charts.red' => l10n.tagPickerColorRed,
      'charts.orange' => l10n.tagPickerColorOrange,
      'charts.yellow' => l10n.tagPickerColorYellow,
      'charts.green' => l10n.tagPickerColorGreen,
      'terminal.ansiCyan' => l10n.tagPickerColorCyan,
      'charts.blue' => l10n.tagPickerColorBlue,
      'charts.purple' => l10n.tagPickerColorPurple,
      'terminal.ansiMagenta' => l10n.tagPickerColorMagenta,
      _ => l10n.tagPickerColorNeutral,
    };

/// Accessible display label for [tag]: its text label, or its localized color
/// name when color-only.
String threadTagDisplayLabel(ThreadTag tag, AppLocalizations l10n) =>
    tag.hasLabel ? tag.label : threadTagColorName(tag.color, l10n);

/// Renders a single [ThreadTag]: a crisp color dot when [ThreadTag.isColorOnly]
/// (or [dotOnly] is true), or a compact tinted badge with text when labeled.
class ThreadTagChip extends StatelessWidget {
  const ThreadTagChip({
    super.key,
    required this.tag,
    this.dotOnly = false,
    this.maxLabelWidth = 72.0,
    this.onSolidSelection = false,
  });

  final ThreadTag tag;

  /// Forces the compact color-dot representation even if [tag] has a label
  /// (used as the narrow-width fallback in [GiveWayRow]).
  final bool dotOnly;

  /// Caps the label pill width so a long tag never crowds out a row title.
  final double maxLabelWidth;

  /// True when drawn over a solid high-luminance-foreground selection fill in a
  /// light theme so text pills retain crisp legibility.
  final bool onSolidSelection;

  static const dotSize = 8.0;

  @override
  Widget build(BuildContext context) {
    final baseColor = threadTagColor(tag.color);
    if (dotOnly || tag.isColorOnly) {
      final dotColor = onSolidSelection
          ? Color.lerp(baseColor, Colors.white, 0.35)!
          : baseColor;
      return Container(
        width: dotSize,
        height: dotSize,
        decoration: BoxDecoration(
          color: dotColor,
          shape: BoxShape.circle,
          border: onSolidSelection || themeColors.highContrast
              ? Border.all(
                  color: Colors.white.withValues(alpha: 0.45),
                  width: 0.75,
                )
              : null,
        ),
      );
    }

    final dark = themeColors.dark;
    final highContrast = themeColors.highContrast;
    final textColor = onSolidSelection ? Colors.white : baseColor;
    final fillColor = onSolidSelection
        ? Colors.white.withValues(alpha: 0.22)
        : baseColor.withValues(alpha: dark ? 0.18 : 0.14);
    final borderColor = onSolidSelection
        ? Colors.white.withValues(alpha: 0.38)
        : baseColor.withValues(
            alpha: highContrast ? 0.8 : (dark ? 0.30 : 0.24),
          );

    return Container(
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: borderColor, width: 0.75),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxLabelWidth),
        child: Text(
          tag.label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: textColor,
            fontSize: 10.5,
            height: 1.15,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

/// Renders a compact horizontal strip of conversation tags placed directly
/// after the leading status/loading slot and before the conversation title.
///
/// Produces a zero-size widget when [tags] is empty so untagged rows incur zero
/// layout delta.
class ThreadTagStrip extends StatelessWidget {
  const ThreadTagStrip({
    super.key,
    required this.tags,
    this.compact = false,
    this.maxVisible = defaultMaxVisible,
    this.onSolidSelection = false,
  });

  /// Maximum tags rendered inline before collapsing the remainder into `+N`.
  static const defaultMaxVisible = 3;

  final List<ThreadTag> tags;
  final bool compact;
  final int maxVisible;
  final bool onSolidSelection;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) return const SizedBox.shrink();
    final visible = tags.length > maxVisible ? tags.take(maxVisible) : tags;
    final overflow = tags.length - visible.length;
    final gap = compact ? 3.5 : 4.0;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, tag) in visible.indexed) ...[
            if (index > 0) SizedBox(width: gap),
            ThreadTagChip(
              tag: tag,
              dotOnly: compact,
              onSolidSelection: onSolidSelection,
            ),
          ],
          if (overflow > 0) ...[
            SizedBox(width: gap),
            Text(
              '+$overflow',
              style: TextStyle(
                color: onSolidSelection ? Colors.white : AppColors.textFaint,
                fontSize: 10,
                height: 1.15,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
