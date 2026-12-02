import 'dart:async';

import 'package:flutter/material.dart';

import '../../ide/ide_menu.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;

/// A setting's choice, a dropdown of the others: as wide as the choice
/// shown (or [width]), its chevron after it.
class SettingsDropdown extends StatefulWidget {
  const SettingsDropdown({
    super.key,
    required this.current,
    required this.semanticLabel,
    required this.entries,
    this.width,
  });

  /// The choice in effect, as shown.
  final String current;

  /// The setting and its choice, as read out.
  final String semanticLabel;
  final List<IdeMenuEntry> Function() entries;
  final double? width;

  @override
  State<SettingsDropdown> createState() => _SettingsDropdownState();
}

class _SettingsDropdownState extends State<SettingsDropdown> {
  bool _hover = false;
  bool _openMenu = false;

  @override
  void deactivate() {
    _hover = false;
    _openMenu = false;
    super.deactivate();
  }

  Future<void> _open() async {
    final box = context.findRenderObject()! as RenderBox;
    if (mounted) setState(() => _openMenu = true);
    try {
      await showIdeMenu(
        context,
        anchor: box.localToGlobal(Offset.zero) & box.size,
        entries: widget.entries(),
      );
    } finally {
      if (mounted) setState(() => _openMenu = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final radius = BorderRadius.circular(6);
    final active = _openMenu;
    final lit = _hover || active;
    final fg = style != null && lit
        ? AppColors.textPrimary
        : colors['dropdown.foreground'];
    final chevronColor = style != null
        ? active
              ? AppColors.accent
              : _hover
              ? AppColors.textPrimary
              : AppColors.textMuted
        : fg;
    // Menu triggers stay flat at rest (no button fill, border, or elevation)
    // and reveal a restrained optical sheen on hover or while the menu is open.
    final control = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      width: widget.width,
      height: 26,
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.only(left: 9, right: 6),
      decoration: BoxDecoration(
        color: style != null
            ? null
            : (_hover ? AppColors.hover : Colors.transparent),
        gradient: style != null
            ? active
                  ? LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [style.selectedFillStart, style.selectedFillEnd],
                    )
                  : _hover
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [style.rowHoverTop, style.rowHoverBottom],
                    )
                  : null
            : null,
        borderRadius: radius,
        border: style == null
            ? Border.all(color: AppColors.borderStrong)
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            fit: widget.width == null ? FlexFit.loose : FlexFit.tight,
            child: Text(
              widget.current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg, fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 4),
          Icon(Codicons.chevronDown, size: 13, color: chevronColor),
        ],
      ),
    );
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: () => unawaited(_open()),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(_open()),
          child: style != null
              ? OpticalHoverRim(
                  scale: SpecularScale.compact,
                  borderRadius: radius,
                  selected: active,
                  showStaticRim: active,
                  staticRimTopColor: style.selectedOutlineTop,
                  staticRimBottomColor: style.selectedOutlineBottom,
                  child: control,
                )
              : control,
        ),
      ),
    );
  }
}
