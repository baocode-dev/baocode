import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat/widgets/hover_builder.dart';
import '../icons/project_icon_view.dart';
import '../ide/ide_hover.dart';
import '../ide/ide_menu.dart' show IdeMenuColors;
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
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
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: borderColor, width: 0.75),
      ),
      child: Center(
        widthFactor: 1,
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

/// Compact inline tag picker section embedded directly in a conversation's
/// context menu so existing tags can be toggled in a single click without
/// navigating a hover submenu.
class ThreadTagMenuSection extends StatelessWidget {
  const ThreadTagMenuSection({
    super.key,
    required this.tags,
    required this.isSelected,
    this.isPartial,
    required this.onToggle,
    required this.onCreate,
    required this.onEdit,
  });

  /// Scroll cap (~4 rows of pills) so large tag sets stay bounded inside the
  /// context menu while keeping the header actions pinned above.
  static const maxTagsHeight = 118.0;
  static const pillHeight = 22.0;

  final List<ThreadTag> tags;
  final bool Function(ThreadTag tag) isSelected;
  final bool Function(ThreadTag tag)? isPartial;
  final ValueChanged<ThreadTag> onToggle;
  final VoidCallback onCreate;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.sidebarTags,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                  ),
                ),
              ),
              _MenuTagActionButton(
                icon: Icons.add_rounded,
                iconSize: 14,
                label: l10n.sidebarNewTag,
                onTap: onCreate,
              ),
              const SizedBox(width: 2),
              _MenuTagActionButton(
                icon: Icons.edit_outlined,
                iconSize: 12.5,
                label: l10n.sidebarEditTags,
                onTap: onEdit,
              ),
            ],
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final wrapWidth = constraints.maxWidth.isFinite
                ? math.max(48.0, constraints.maxWidth - 16.0)
                : 192.0;
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: maxTagsHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
                child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final tag in tags)
                      _MenuTagPill(
                        tag: tag,
                        l10n: l10n,
                        selected: isSelected(tag),
                        partial: isPartial?.call(tag) ?? false,
                        maxWidth: wrapWidth,
                        onTap: () => onToggle(tag),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _MenuTagPill extends StatelessWidget {
  const _MenuTagPill({
    required this.tag,
    required this.l10n,
    required this.selected,
    required this.partial,
    required this.maxWidth,
    required this.onTap,
  });

  final ThreadTag tag;
  final AppLocalizations l10n;
  final bool selected;
  final bool partial;
  final double maxWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final baseColor = threadTagColor(tag.color);
    final colors = themeColors;
    final dark = colors.dark;
    final highContrast = colors.highContrast;
    final displayLabel = threadTagDisplayLabel(tag, l10n);
    final hasStatusIcon = selected || partial;
    final leftPad = tag.isColorOnly ? 6.0 : 7.0;
    final rightPad = hasStatusIcon ? 5.0 : 7.0;
    final borderWidth = selected ? 1.25 : (partial ? 1.0 : 0.75);
    final chromeWidth =
        leftPad +
        rightPad +
        borderWidth * 2 +
        (tag.isColorOnly ? 7.5 + 5.0 : 0.0) +
        (hasStatusIcon ? 3.0 + 11.5 : 0.0) +
        1.0;
    final maxLabelWidth = math.max(20.0, maxWidth - chromeWidth);

    return Semantics(
      button: true,
      selected: selected,
      label: displayLabel,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final Color fillColor;
          final Color borderColor;
          final Color textColor;
          if (tag.isColorOnly) {
            fillColor = selected
                ? baseColor.withValues(
                    alpha: dark
                        ? (hovered ? 0.28 : 0.20)
                        : (hovered ? 0.20 : 0.14),
                  )
                : partial
                ? baseColor.withValues(
                    alpha: dark
                        ? (hovered ? 0.20 : 0.14)
                        : (hovered ? 0.16 : 0.11),
                  )
                : hovered
                ? colors['toolbar.hoverBackground']
                : baseColor.withValues(alpha: dark ? 0.08 : 0.06);
            borderColor = selected
                ? baseColor.withValues(
                    alpha: highContrast ? 1.0 : (dark ? 0.88 : 0.78),
                  )
                : partial
                ? baseColor.withValues(
                    alpha: highContrast ? 0.95 : (dark ? 0.65 : 0.55),
                  )
                : hovered
                ? baseColor.withValues(
                    alpha: highContrast ? 1.0 : (dark ? 0.50 : 0.42),
                  )
                : highContrast
                ? colors['contrastBorder']
                : AppColors.borderStrong.withValues(alpha: 0.7);
            textColor = selected || hovered
                ? AppColors.text
                : AppColors.textMuted;
          } else {
            fillColor = selected
                ? baseColor.withValues(
                    alpha: dark
                        ? (hovered ? 0.34 : 0.26)
                        : (hovered ? 0.26 : 0.20),
                  )
                : partial
                ? baseColor.withValues(
                    alpha: dark
                        ? (hovered ? 0.28 : 0.20)
                        : (hovered ? 0.22 : 0.15),
                  )
                : baseColor.withValues(
                    alpha: dark
                        ? (hovered ? 0.24 : 0.14)
                        : (hovered ? 0.18 : 0.11),
                  );
            borderColor = selected
                ? baseColor.withValues(
                    alpha: highContrast ? 1.0 : (dark ? 0.88 : 0.78),
                  )
                : partial
                ? baseColor.withValues(
                    alpha: highContrast ? 0.95 : (dark ? 0.65 : 0.55),
                  )
                : baseColor.withValues(
                    alpha: highContrast
                        ? (hovered ? 1.0 : 0.75)
                        : dark
                        ? (hovered ? 0.52 : 0.28)
                        : (hovered ? 0.44 : 0.22),
                  );
            textColor = tag.color == null && (selected || hovered)
                ? AppColors.text
                : baseColor;
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              height: ThreadTagMenuSection.pillHeight,
              padding: EdgeInsets.only(left: leftPad, right: rightPad),
              decoration: BoxDecoration(
                color: fillColor,
                borderRadius: BorderRadius.circular(5.5),
                border: Border.all(color: borderColor, width: borderWidth),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (tag.isColorOnly) ...[
                    Container(
                      width: 7.5,
                      height: 7.5,
                      decoration: BoxDecoration(
                        color: baseColor,
                        shape: BoxShape.circle,
                        border: highContrast
                            ? Border.all(
                                color: Colors.white.withValues(alpha: 0.45),
                                width: 0.75,
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxLabelWidth),
                    child: Text(
                      displayLabel,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textColor,
                        fontSize: 11.5,
                        height: 1.15,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.check_rounded,
                      size: 11.5,
                      color: tag.color == null ? textColor : baseColor,
                    ),
                  ] else if (partial) ...[
                    const SizedBox(width: 3),
                    Icon(
                      Icons.remove_rounded,
                      size: 11.5,
                      color: tag.color == null ? textColor : baseColor,
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MenuTagActionButton extends StatelessWidget {
  const _MenuTagActionButton({
    required this.icon,
    required this.iconSize,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final double iconSize;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return IdeHover(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        child: HoverBuilder(
          cursor: SystemMouseCursors.click,
          builder: (context, hovered) {
            final outline = hovered && colors.highContrast
                ? IdeMenuColors.selectionBorder
                : null;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Container(
                width: 20,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered
                      ? colors['toolbar.hoverBackground']
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(4.5),
                  border: outline == null ? null : Border.all(color: outline),
                ),
                child: Icon(
                  icon,
                  size: iconSize,
                  color: hovered ? AppColors.text : AppColors.textMuted,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Right-hand column rendered beside the sidebar grouping/sort menu for
/// multi-select conversation tag filtering.
///
/// Matches the "All" state-machine semantics of the priority filter bar:
/// - Empty [selectedTagIds] checks "All" (shows all conversations including
///   untagged ones).
/// - Tapping a tag toggles it in [selectedTagIds] without closing the popover,
///   supporting multi-select; unselecting the last tag returns to "All".
/// - Tapping "All" clears all active tag filters immediately.
class ThreadTagFilterPanel extends StatelessWidget {
  const ThreadTagFilterPanel({
    super.key,
    required this.tags,
    required this.selectedTagIds,
    required this.onClear,
    required this.onToggle,
  });

  /// Height cap for the tag list (~8 rows at 28px each before scrolling).
  static const maxListHeight = 224.0;
  static const rowHeight = 28.0;

  final List<ThreadTag> tags;
  final Set<String> selectedTagIds;
  final VoidCallback onClear;
  final ValueChanged<ThreadTag> onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final allSelected = selectedTagIds.isEmpty;
    final dividerColor =
        ThemeSurfaceStyle.current?.cardHeaderDividerColor ??
        themeColors['menu.separatorBackground'];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TagFilterRow(
          label: l10n.sidebarAttentionFilterAll,
          checked: allSelected,
          onTap: onClear,
          content: (context, foreground, hovered, onSolidSelection) => Row(
            children: [
              Icon(
                Codicons.layers,
                size: 14,
                color: hovered || allSelected
                    ? foreground
                    : AppColors.textMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.sidebarAttentionFilterAll,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 12.5,
                    fontWeight: allSelected ? FontWeight.w500 : null,
                  ),
                ),
              ),
            ],
          ),
        ),
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          color: dividerColor,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: maxListHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final tag in tags)
                  _TagFilterRow(
                    label: threadTagDisplayLabel(tag, l10n),
                    checked: selectedTagIds.contains(tag.id),
                    onTap: () => onToggle(tag),
                    content: (context, foreground, hovered, onSolidSelection) =>
                        Row(
                          children: [
                            if (tag.isColorOnly) ...[
                              ThreadTagChip(
                                tag: tag,
                                onSolidSelection: onSolidSelection,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  threadTagColorName(tag.color, l10n),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color:
                                        hovered ||
                                            selectedTagIds.contains(tag.id)
                                        ? foreground
                                        : AppColors.textMuted,
                                    fontSize: 12.5,
                                    fontWeight: selectedTagIds.contains(tag.id)
                                        ? FontWeight.w500
                                        : null,
                                  ),
                                ),
                              ),
                            ] else
                              Flexible(
                                child: ThreadTagChip(
                                  tag: tag,
                                  maxLabelWidth: 124,
                                  onSolidSelection: onSolidSelection,
                                ),
                              ),
                          ],
                        ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TagFilterRow extends StatelessWidget {
  const _TagFilterRow({
    required this.label,
    required this.checked,
    required this.onTap,
    required this.content,
  });

  final String label;
  final bool checked;
  final VoidCallback onTap;
  final Widget Function(
    BuildContext context,
    Color foreground,
    bool hovered,
    bool onSolidSelection,
  )
  content;

  Widget _surface({
    required ThemeSurfaceStyle? style,
    required Color? outline,
    required bool highlighted,
    required Widget child,
  }) {
    if (style != null) {
      final showRim = checked || highlighted;
      return OpticalHoverRim(
        scale: SpecularScale.compact,
        borderRadius: BorderRadius.circular(6),
        selected: checked,
        showStaticRim: showRim,
        staticRimTopColor: checked
            ? style.menuSelectedRimTop
            : highlighted
            ? style.hoverRimTop
            : null,
        staticRimBottomColor: checked
            ? style.menuSelectedRimBottom
            : highlighted
            ? style.hoverRimBottom
            : null,
        showInnerTopHighlight: false,
        enabled: !themeColors.highContrast,
        height: ThreadTagFilterPanel.rowHeight,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        backgroundDuration: const Duration(milliseconds: 110),
        backgroundGradient: checked
            ? LinearGradient(
                colors: [
                  style.menuSelectedFillStart,
                  style.menuSelectedFillEnd,
                ],
              )
            : highlighted
            ? LinearGradient(colors: [style.hoverFillStart, style.hoverFillEnd])
            : null,
        child: child,
      );
    }
    return Container(
      height: ThreadTagFilterPanel.rowHeight,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: highlighted
            ? IdeMenuColors.selectionBackground
            : Colors.transparent,
        borderRadius: BorderRadius.circular(5),
      ),
      foregroundDecoration: outline == null
          ? null
          : BoxDecoration(
              border: Border.all(color: outline),
              borderRadius: BorderRadius.circular(5),
            ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    return Semantics(
      button: true,
      selected: checked,
      label: label,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) {
          final foreground = style != null && (hovered || checked)
              ? AppColors.textPrimary
              : hovered
              ? IdeMenuColors.selectionForeground
              : IdeMenuColors.foreground;
          final outline = hovered && colors.highContrast
              ? IdeMenuColors.selectionBorder
              : null;
          final onSolidSelection =
              hovered &&
              style == null &&
              !colors.dark &&
              IdeMenuColors.selectionForeground.computeLuminance() > 0.5;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: _surface(
              style: style,
              outline: outline,
              highlighted: hovered,
              child: Row(
                children: [
                  Expanded(
                    child: content(
                      context,
                      foreground,
                      hovered,
                      onSolidSelection,
                    ),
                  ),
                  if (checked) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: style != null
                          ? style.selectedTimeColor
                          : foreground,
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
