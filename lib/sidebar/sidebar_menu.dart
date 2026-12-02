import 'package:flutter/material.dart';

import '../chat/floating/floating_layer.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../theme/app_theme.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;

class SidebarMenuItem {
  const SidebarMenuItem(
    this.label, {
    required this.onSelected,
    this.icon,
    this.checked = false,
    this.destructive = false,
    this.detail,
    this.leading,
  }) : divider = false;

  /// A line between items.
  const SidebarMenuItem.divider()
    : label = '',
      onSelected = _none,
      icon = null,
      checked = false,
      destructive = false,
      detail = null,
      leading = null,
      divider = true;

  static void _none() {}

  final String label;
  final VoidCallback onSelected;
  final IconData? icon;
  final bool checked;
  final bool destructive;

  /// Fainter, after the label.
  final String? detail;

  /// In place of [icon].
  final Widget? leading;
  final bool divider;
}

/// Opens a menu of [items] from [child]: [builder] gets the state, whose
/// [SidebarMenuState.open] shows it under the child or, given a pointer
/// position (a right click), at that point.
class SidebarMenu extends StatefulWidget {
  const SidebarMenu({
    super.key,
    required this.items,
    required this.builder,
    this.placement = (side: FloatingSide.bottom, align: FloatingAlign.start),
    this.width = 184,
  });

  final List<SidebarMenuItem> Function() items;
  final Widget Function(BuildContext context, SidebarMenuState menu) builder;
  final FloatingPlacement placement;
  final double width;

  @override
  State<SidebarMenu> createState() => SidebarMenuState();
}

class SidebarMenuState extends State<SidebarMenu> {
  final Object _tapRegion = Object();
  bool _open = false;

  /// Where to open, in the child's coordinates; null for under it.
  Offset? _at;

  bool get isOpen => _open;

  @override
  void dispose() {
    if (_open) FloatingRegistry.closePopover(this);
    super.dispose();
  }

  /// Opens the menu, at [globalPosition] if given; toggles it when opened
  /// the same way again.
  void open([Offset? globalPosition]) {
    if (_open && globalPosition == null) {
      close();
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    setState(() {
      _open = true;
      _at = globalPosition == null || box == null
          ? null
          : box.globalToLocal(globalPosition);
    });
    FloatingRegistry.openPopover(this, () {
      if (mounted) close();
    });
  }

  void close() {
    if (!_open) return;
    setState(() => _open = false);
    FloatingRegistry.closePopover(this);
  }

  void _select(SidebarMenuItem item) {
    close();
    item.onSelected();
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    return FloatingLayer(
      visible: _open,
      placement: at == null
          ? widget.placement
          : (side: FloatingSide.bottom, align: FloatingAlign.start),
      gap: at == null ? 4 : 2,
      anchorRect: at == null
          ? null
          : (box) => Rect.fromLTWH(box.left + at.dx, box.top + at.dy, 0, 0),
      tapRegionGroupId: _tapRegion,
      onTapOutside: close,
      builder: _buildMenu,
      child: TapRegion(
        groupId: _tapRegion,
        child: widget.builder(context, this),
      ),
    );
  }

  Widget _buildMenu(BuildContext context) {
    final items = widget.items();
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final radius = BorderRadius.circular(8);
    final list = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items)
          if (item.divider)
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              color:
                  style?.cardHeaderDividerColor ??
                  colors['menu.separatorBackground'],
            )
          else
            _MenuRow(item: item, onTap: () => _select(item)),
      ],
    );
    if (style != null) {
      return SizedBox(
        width: widget.width,
        child: OpticalHoverRim(
          scale: SpecularScale.surface,
          borderRadius: radius,
          enabled: !colors.highContrast,
          showStaticRim: true,
          showInnerTopHighlight: true,
          outsetShadows: colors.highContrast ? null : style.elev3Shadows,
          child: OpticalFrostedSurface(
            borderRadius: radius,
            topColor: style.popoverSurfaceTop,
            bottomColor: style.popoverSurfaceBottom,
            blurSigma: 18,
            child: Padding(padding: const EdgeInsets.all(4), child: list),
          ),
        ),
      );
    }
    return Container(
      width: widget.width,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors['menu.background'],
        borderRadius: radius,
        border: Border.all(color: colors['menu.border']),
        boxShadow: [
          BoxShadow(
            color: colors['widget.shadow'],
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: list,
    );
  }
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({required this.item, required this.onTap});

  final SidebarMenuItem item;
  final VoidCallback onTap;

  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _hovered = false;

  @override
  void deactivate() {
    _hovered = false;
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // As upstream's menus: the hovered item selected.
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final destructiveColor = colors['errorForeground'];
    final color = item.destructive
        ? destructiveColor
        : style != null && (_hovered || item.checked)
        ? AppColors.textPrimary
        : colors[_hovered ? 'menu.selectionForeground' : 'menu.foreground'];
    final outline = _hovered ? colors.get('menu.selectionBorder') : null;
    final rowRadius = BorderRadius.circular(style != null ? 6 : 5);
    final rowBody = Row(
      children: [
        if (item.leading case final leading?) ...[
          SizedBox.square(dimension: 14, child: Center(child: leading)),
          const SizedBox(width: 8),
        ] else if (item.icon case final icon?) ...[
          Icon(
            icon,
            size: 14,
            color: item.destructive
                ? color
                : style != null && _hovered
                ? AppColors.textPrimary
                : AppColors.textMuted,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 12.5,
              fontWeight: style != null && item.checked
                  ? FontWeight.w500
                  : null,
            ),
          ),
        ),
        if (item.detail case final detail?) ...[
          const SizedBox(width: 8),
          Text(
            detail,
            style: TextStyle(color: AppColors.textFaint, fontSize: 11.5),
          ),
        ],
        if (item.checked) ...[
          const SizedBox(width: 6),
          Icon(
            Icons.check_rounded,
            size: 14,
            color: style != null ? style.selectedTimeColor : color,
          ),
        ],
      ],
    );
    final Widget row;
    if (style != null) {
      final box = AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          gradient: _hovered
              ? item.destructive
                    ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          destructiveColor.withValues(alpha: 0.16),
                          destructiveColor.withValues(alpha: 0.08),
                        ],
                      )
                    : LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [style.rowHoverTop, style.rowHoverBottom],
                      )
              : item.checked
              ? LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    style.selectedFillStart.withValues(alpha: 0.08),
                    style.selectedFillEnd.withValues(alpha: 0.015),
                  ],
                )
              : null,
          borderRadius: rowRadius,
        ),
        child: rowBody,
      );
      row = OpticalHoverRim(
        scale: SpecularScale.compact,
        borderRadius: rowRadius,
        selected: item.checked,
        showStaticRim: item.checked && !_hovered,
        staticRimTopColor: style.selectedOutlineTop.withValues(alpha: 0.14),
        staticRimBottomColor: style.selectedOutlineBottom.withValues(
          alpha: 0.05,
        ),
        showInnerTopHighlight: _hovered,
        semanticTint: item.destructive ? destructiveColor : null,
        enabled: !colors.highContrast,
        child: box,
      );
    } else {
      row = Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: _hovered
              ? colors['menu.selectionBackground']
              : Colors.transparent,
          borderRadius: rowRadius,
        ),
        foregroundDecoration: outline == null
            ? null
            : BoxDecoration(
                border: Border.all(color: outline),
                borderRadius: rowRadius,
              ),
        child: rowBody,
      );
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: row,
      ),
    );
  }
}
