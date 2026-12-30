import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/floating/floating_layer.dart';
import '../chat/floating/floating_placement.dart';
import '../chat/floating/floating_registry.dart';
import '../ide/ide_menu.dart' show IdeMenuColors;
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
  }) : divider = false,
       customBuilder = null;

  /// A line between items.
  const SidebarMenuItem.divider()
    : label = '',
      onSelected = _none,
      icon = null,
      checked = false,
      destructive = false,
      detail = null,
      leading = null,
      divider = true,
      customBuilder = null;

  /// An inline custom section rendered inside the menu surface.
  /// Call the provided callback to dismiss the menu when an action completes.
  const SidebarMenuItem.custom({
    required Widget Function(BuildContext context, VoidCallback close) builder,
  }) : label = '',
       onSelected = _none,
       icon = null,
       checked = false,
       destructive = false,
       detail = null,
       leading = null,
       divider = false,
       customBuilder = builder;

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

  /// Builds an inline custom widget inside the menu surface when non-null.
  final Widget Function(BuildContext context, VoidCallback close)?
  customBuilder;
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
    this.sidePanelBuilder,
    this.sidePanelWidth = 176,
  });

  final List<SidebarMenuItem> Function() items;
  final Widget Function(BuildContext context, SidebarMenuState menu) builder;
  final FloatingPlacement placement;
  final double width;

  /// Optional right-hand column rendered beside [items] inside the same menu
  /// surface, separated by a 1px vertical hairline divider. Returning `null`
  /// renders the standard single-column menu.
  final Widget? Function(BuildContext context, VoidCallback close)?
  sidePanelBuilder;

  /// Width of the right-hand column built by [sidePanelBuilder].
  final double sidePanelWidth;

  @override
  State<SidebarMenu> createState() => SidebarMenuState();
}

class SidebarMenuState extends State<SidebarMenu> {
  final Object _tapRegion = Object();
  bool _open = false;
  bool _listeningKeys = false;
  int _openGeneration = 0;

  /// Where to open, in the child's coordinates; null for under it.
  Offset? _at;

  bool get isOpen => _open;

  @override
  void dispose() {
    _stopListeningKeys();
    if (_open) FloatingRegistry.closePopover(this);
    super.dispose();
  }

  void _startListeningKeys() {
    if (_listeningKeys) return;
    _listeningKeys = true;
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
  }

  void _stopListeningKeys() {
    if (!_listeningKeys) return;
    _listeningKeys = false;
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
  }

  /// Opens the menu, at [globalPosition] if given; toggles it when opened
  /// the same way again.
  void open([Offset? globalPosition]) {
    if (_open && globalPosition == null) {
      close();
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    _openGeneration++;
    setState(() {
      _open = true;
      _at = globalPosition == null || box == null
          ? null
          : box.globalToLocal(globalPosition);
    });
    _startListeningKeys();
    FloatingRegistry.openPopover(this, () {
      if (mounted) close();
    }, onKey: _handleKey);
  }

  KeyEventResult? _handleKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      close();
      return KeyEventResult.handled;
    }
    return null;
  }

  // Fallback for when focus is outside widgets that call
  // FloatingRegistry.handleKey: defer to a microtask so a focused list or
  // composer still gets to handle Escape first without clearing its selection.
  bool _handleHardwareKey(KeyEvent event) {
    if (_open &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      final generation = _openGeneration;
      scheduleMicrotask(() {
        if (mounted && _open && _openGeneration == generation) close();
      });
    }
    return false;
  }

  void close() {
    if (!_open) return;
    _stopListeningKeys();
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
    final sidePanel = widget.sidePanelBuilder?.call(context, close);
    final leftColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items)
          if (item.divider)
            const _MenuDivider()
          else if (item.customBuilder case final builder?)
            builder(context, close)
          else
            _MenuRow(item: item, onTap: () => _select(item)),
      ],
    );
    if (sidePanel == null) {
      return _MenuSurface(width: widget.width, child: leftColumn);
    }
    const dividerGap = 9.0;
    final leftWidth = widget.width - 10.0;
    final totalWidth = widget.width + dividerGap + widget.sidePanelWidth;
    final dividerColor =
        ThemeSurfaceStyle.current?.cardHeaderDividerColor ??
        themeColors['menu.separatorBackground'];
    return _MenuSurface(
      width: totalWidth,
      child: Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: leftWidth, child: leftColumn),
              const SizedBox(width: dividerGap),
              Expanded(child: sidePanel),
            ],
          ),
          Positioned(
            left: leftWidth + 4,
            top: 4,
            bottom: 4,
            width: 1,
            child: ColoredBox(color: dividerColor),
          ),
        ],
      ),
    );
  }
}

class _MenuSurface extends StatelessWidget {
  const _MenuSurface({required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = themeColors;
    return OpticalDialogSurface.wrap(
      width: width,
      padding: const EdgeInsets.all(4),
      borderRadius: BorderRadius.circular(8),
      showTopHighlight: false,
      showTopAura: false,
      shadows: ThemeSurfaceStyle.current?.menuShadows,
      fallbackDecoration: BoxDecoration(
        color: colors['menu.background'],
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors['menu.border']),
        boxShadow: [
          BoxShadow(
            color: colors['widget.shadow'],
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _MenuDivider extends StatelessWidget {
  const _MenuDivider();

  @override
  Widget build(BuildContext context) => Container(
    height: 1,
    margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
    color:
        ThemeSurfaceStyle.current?.cardHeaderDividerColor ??
        themeColors['menu.separatorBackground'],
  );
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

  Widget _surface({
    required ThemeSurfaceStyle? style,
    required Color destructiveColor,
    required Color? outline,
    required bool highlighted,
    required Widget child,
  }) {
    if (style != null) {
      final item = widget.item;
      final showRim = item.checked || highlighted;
      return OpticalHoverRim(
        scale: SpecularScale.compact,
        borderRadius: BorderRadius.circular(6),
        selected: item.checked,
        showStaticRim: showRim,
        staticRimTopColor: item.checked
            ? style.menuSelectedRimTop
            : item.destructive && highlighted
            ? destructiveColor.withValues(alpha: 0.32)
            : highlighted
            ? style.hoverRimTop
            : null,
        staticRimBottomColor: item.checked
            ? style.menuSelectedRimBottom
            : item.destructive && highlighted
            ? destructiveColor.withValues(alpha: 0.14)
            : highlighted
            ? style.hoverRimBottom
            : null,
        showInnerTopHighlight: false,
        semanticTint: item.destructive ? destructiveColor : null,
        enabled: !themeColors.highContrast,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        backgroundDuration: const Duration(milliseconds: 110),
        backgroundGradient: item.checked
            ? LinearGradient(
                colors: [
                  style.menuSelectedFillStart,
                  style.menuSelectedFillEnd,
                ],
              )
            : highlighted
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
                      colors: [style.hoverFillStart, style.hoverFillEnd],
                    )
            : null,
        child: child,
      );
    }
    return Container(
      height: 28,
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
    final item = widget.item;
    final highlighted = _hovered;
    // As upstream's menus: the hovered item selected.
    final colors = themeColors;
    final style = ThemeSurfaceStyle.current;
    final destructiveColor = colors['errorForeground'];
    final color = item.destructive
        ? destructiveColor
        : style != null && (highlighted || item.checked)
        ? AppColors.textPrimary
        : highlighted
        ? IdeMenuColors.selectionForeground
        : IdeMenuColors.foreground;
    final outline = highlighted && colors.highContrast
        ? IdeMenuColors.selectionBorder
        : null;
    return Semantics(
      button: true,
      label: item.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: _surface(
            style: style,
            destructiveColor: destructiveColor,
            outline: outline,
            highlighted: highlighted,
            child: Row(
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
                        : style != null && highlighted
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
                    style: TextStyle(
                      color: AppColors.textFaint,
                      fontSize: 11.5,
                    ),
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
            ),
          ),
        ),
      ),
    );
  }
}
