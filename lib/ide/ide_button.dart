/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// VS Code's text button (`.monaco-text-button`), in the color theme.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/base/browser/ui/button/button.css and button.ts, with the color
// theme's `button.*` colors (platform/theme/browser/defaultStyles.ts
// `defaultButtonStyles`).

import 'package:flutter/material.dart';

import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import 'ide_hover.dart';
import 'ide_spinning.dart';

/// The color theme's `button.*` colors.
abstract final class IdeButtonColors {
  static Color get background => themeColors['button.background'];
  static Color get hoverBackground => themeColors['button.hoverBackground'];
  static Color get foreground => themeColors['button.foreground'];

  /// Transparent where the theme has none: there is always a border.
  static Color get border => themeColors['button.border'];
  static Color get secondaryBackground =>
      themeColors['button.secondaryBackground'];
  static Color get secondaryHoverBackground =>
      themeColors['button.secondaryHoverBackground'];
  static Color get secondaryForeground =>
      themeColors['button.secondaryForeground'];

  /// `button.secondaryBorder`, else `button.border`.
  static Color get secondaryBorder =>
      themeColors.get('button.secondaryBorder') ?? border;

  /// Between a split button's parts.
  static Color get separator => themeColors['button.separator'];
}

/// A text button: 12px text, `padding: 4px 8px`, 4px corners, a 1px
/// border; [secondary] for all but a group's first.
class IdeButton extends StatefulWidget {
  const IdeButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.leading,
    this.spinning = false,
    this.counts = const [],
    this.secondary = false,
    this.expand = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    this.onDropdown,
    this.dropdownTooltip,
    this.radius = 4,
  });

  /// Its corners: [Islands.controlRadius]'s on a card.
  final double radius;

  /// A split button's arrow after [label] (as `.monaco-button-dropdown`),
  /// which opens a menu by the button's rect (global); it works while the
  /// button is disabled too.
  final ValueChanged<Rect>? onDropdown;
  final String? dropdownTooltip;

  final String label;
  final VoidCallback? onPressed;

  /// A 16px codicon before [label], as `$(icon) label` gives.
  final IconData? icon;

  /// What is not a codicon in [icon]'s place (a logo), drawn in the
  /// button's color as the icons are (its [IconTheme]).
  final Widget? leading;

  /// `$(sync~spin)` in [icon]'s place.
  final bool spinning;

  /// After [label], each count and its icon (` 2$(arrow-up)`).
  final List<(int, IconData)> counts;
  final bool secondary;

  /// Less in a bar lower than a button, e.g. a title bar.
  final EdgeInsets padding;

  /// As wide as it may be (`width: 100%`), else as its label.
  final bool expand;

  @override
  State<IdeButton> createState() => _IdeButtonState();
}

class _IdeButtonState extends State<IdeButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  void deactivate() {
    _hover = false;
    _pressed = false;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final secondary = widget.secondary;
    final foreground = secondary
        ? IdeButtonColors.secondaryForeground
        : IdeButtonColors.foreground;
    final style = TextStyle(fontSize: 12, height: 16 / 12, color: foreground);
    // With counts, one line: they keep their room, the label gives way.
    final counted = widget.counts.isNotEmpty;
    Widget label = Text(
      widget.label,
      textAlign: TextAlign.center,
      maxLines: counted ? 1 : null,
      overflow: counted ? TextOverflow.ellipsis : null,
      style: style,
    );
    final icon = widget.spinning
        ? IdeSpinning(Icon(Codicons.sync, size: 16, color: foreground))
        : widget.leading != null
        ? IconTheme.merge(
            data: IconThemeData(size: 16, color: foreground),
            child: widget.leading!,
          )
        : widget.icon == null
        ? null
        : Icon(widget.icon, size: 16, color: foreground);
    if (icon != null || counted) {
      label = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?icon,
          // An empty label: the icon alone.
          if (widget.label.isNotEmpty) ...[
            if (icon != null) const SizedBox(width: 4),
            Flexible(child: label),
          ],
          for (final (count, icon) in widget.counts) ...[
            Text(' $count', style: style),
            // `.monaco-text-button .codicon { margin: 0 0.2em }`.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2.4),
              child: Icon(icon, size: 16, color: foreground),
            ),
          ],
        ],
      );
    }
    final dropdown = widget.onDropdown;
    final surfaceStyle = ThemeSurfaceStyle.current;
    final lit = _hover && (enabled || dropdown != null);
    final radius = BorderRadius.circular(widget.radius);
    final background = secondary
        ? (lit
              ? IdeButtonColors.secondaryHoverBackground
              : IdeButtonColors.secondaryBackground)
        : (lit ? IdeButtonColors.hoverBackground : IdeButtonColors.background);
    final decoration = surfaceStyle != null
        ? BoxDecoration(
            gradient: secondary
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: lit
                        ? [
                            surfaceStyle.glassButtonHoverTop,
                            surfaceStyle.glassButtonHoverBottom,
                          ]
                        : [
                            surfaceStyle.glassButtonTop,
                            surfaceStyle.glassButtonBottom,
                          ],
                  )
                : LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: lit
                        ? [
                            Color.lerp(
                              surfaceStyle.sendButtonTop,
                              Colors.white,
                              0.18,
                            )!,
                            Color.lerp(
                              surfaceStyle.sendButtonBottom,
                              Colors.white,
                              0.12,
                            )!,
                          ]
                        : [
                            surfaceStyle.sendButtonTop,
                            surfaceStyle.sendButtonBottom,
                          ],
                  ),
            borderRadius: radius,
            boxShadow: secondary
                ? null
                : lit
                ? [
                    const BoxShadow(
                      color: Color(0x47000000),
                      blurRadius: 3,
                      offset: Offset(0, 1),
                    ),
                    BoxShadow(
                      color: surfaceStyle.sendButtonTop.withValues(alpha: 0.54),
                      blurRadius: 14,
                      spreadRadius: -2,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : surfaceStyle.sendButtonShadows,
          )
        : BoxDecoration(
            color: background,
            border: Border.all(
              color: secondary
                  ? IdeButtonColors.secondaryBorder
                  : IdeButtonColors.border,
            ),
            borderRadius: radius,
          );
    if (dropdown != null) {
      return _split(label, foreground, decoration, surfaceStyle, radius);
    }
    final box = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      padding: widget.padding,
      alignment: widget.expand ? Alignment.center : null,
      decoration: decoration,
      child: label,
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: surfaceStyle != null
                ? AnimatedScale(
                    scale:
                        _pressed &&
                            enabled &&
                            !MediaQuery.disableAnimationsOf(context)
                        ? 0.97
                        : 1.0,
                    duration: const Duration(milliseconds: 90),
                    curve: const Cubic(0.25, 0.46, 0.45, 0.94),
                    child: OpticalHoverRim(
                      scale: SpecularScale.compact,
                      borderRadius: radius,
                      showStaticRim: secondary,
                      showInnerTopHighlight: true,
                      innerTopHighlightColor: secondary
                          ? surfaceStyle.innerTopHighlightColor
                          : surfaceStyle.sendButtonInnerHighlight,
                      semanticTint: secondary
                          ? null
                          : IdeButtonColors.background,
                      outsetShadows: secondary
                          ? surfaceStyle.elev1Shadows
                          : null,
                      enabled: enabled,
                      child: box,
                    ),
                  )
                : box,
          ),
        ),
      ),
    );
  }

  /// [label] and the arrow beside it, a line between.
  Widget _split(
    Widget label,
    Color foreground,
    BoxDecoration decoration,
    ThemeSurfaceStyle? surfaceStyle,
    BorderRadius radius,
  ) {
    final enabled = widget.onPressed != null;
    final padding = widget.padding;
    final arrow = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        final button = context.findRenderObject() as RenderBox?;
        if (button == null) return;
        widget.onDropdown!(button.localToGlobal(Offset.zero) & button.size);
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(3, padding.top, 4, padding.bottom),
        child: Icon(Codicons.chevronDown, size: 14, color: foreground),
      ),
    );
    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      decoration: decoration,
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Flexible(
            fit: widget.expand ? FlexFit.tight : FlexFit.loose,
            child: Semantics(
              button: true,
              enabled: enabled,
              label: widget.label,
              excludeSemantics: true,
              child: MouseRegion(
                cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onPressed,
                  child: Opacity(
                    opacity: enabled ? 1 : 0.4,
                    child: Container(
                      padding: padding.copyWith(right: 6),
                      alignment: widget.expand ? Alignment.center : null,
                      child: label,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 14,
            color: foreground.withValues(alpha: 0.25),
          ),
          Semantics(
            button: true,
            label: widget.dropdownTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: widget.dropdownTooltip == null
                  ? arrow
                  : IdeHover(message: widget.dropdownTooltip!, child: arrow),
            ),
          ),
        ],
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: surfaceStyle != null
          ? OpticalHoverRim(
              scale: SpecularScale.compact,
              borderRadius: radius,
              showStaticRim: widget.secondary,
              showInnerTopHighlight: true,
              innerTopHighlightColor: widget.secondary
                  ? surfaceStyle.innerTopHighlightColor
                  : surfaceStyle.sendButtonInnerHighlight,
              semanticTint: widget.secondary
                  ? null
                  : IdeButtonColors.background,
              outsetShadows: widget.secondary
                  ? surfaceStyle.elev1Shadows
                  : null,
              child: body,
            )
          : body,
    );
  }
}
