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
  Completer<void>? _dismiss;

  @override
  void dispose() {
    _dismiss?.complete();
    super.dispose();
  }

  @override
  void deactivate() {
    _hover = false;
    _openMenu = false;
    super.deactivate();
  }

  void _open() {
    final box = context.findRenderObject()! as RenderBox;
    setState(() => _openMenu = true);
    final dismiss = _dismiss = Completer<void>();
    unawaited(
      showIdeMenu(
        context,
        anchor: box.localToGlobal(Offset.zero) & box.size,
        secondary: true,
        entries: widget.entries(),
        dismiss: dismiss.future,
      ).whenComplete(() {
        if (_dismiss == dismiss) _dismiss = null;
        if (mounted) setState(() => _openMenu = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final lit = _hover || _openMenu;
    final fg = style != null && lit
        ? AppColors.textPrimary
        : colors['dropdown.foreground'];
    final chevronColor = style != null
        ? _openMenu
              ? AppColors.accent
              : _hover
              ? AppColors.textPrimary
              : AppColors.textMuted
        : fg;
    // Menu triggers stay flat at rest (no button fill, border, or elevation)
    // and reveal a restrained optical sheen on hover or while the menu is open.
    final radius = BorderRadius.circular(6);
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: _open,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _open,
          child: OpticalControlSurface(
            tier: OpticalControlTier.row,
            borderRadius: radius,
            hovered: _hover,
            selected: _openMenu,
            width: widget.width,
            height: 26,
            constraints: const BoxConstraints(maxWidth: 260),
            padding: const EdgeInsets.only(left: 9, right: 6),
            fallbackDecoration: BoxDecoration(
              color: _hover ? AppColors.hover : Colors.transparent,
              borderRadius: radius,
              border: Border.all(color: AppColors.borderStrong),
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
          ),
        ),
      ),
    );
  }
}
