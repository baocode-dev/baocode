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
    this.onSelected,
    this.icon,
    this.checked = false,
    this.destructive = false,
    this.detail,
    this.leading,
    this.title,
    this.submenu,
    this.submenuWidth = 188,
    this.keepOpen = false,
  }) : assert(onSelected != null || submenu != null),
       divider = false;

  /// A line between items.
  const SidebarMenuItem.divider()
    : label = '',
      onSelected = _none,
      icon = null,
      checked = false,
      destructive = false,
      detail = null,
      leading = null,
      title = null,
      submenu = null,
      submenuWidth = 188,
      keepOpen = false,
      divider = true;

  static void _none() {}

  final String label;
  final VoidCallback? onSelected;
  final IconData? icon;
  final bool checked;
  final bool destructive;

  /// Fainter, after the label.
  final String? detail;

  /// In place of [icon].
  final Widget? leading;

  /// Optional custom widget in place of the plain [label] text (while [label]
  /// remains the accessible semantics label).
  final Widget? title;

  /// Child menu opened beside this item on hover or click.
  final List<SidebarMenuItem> Function()? submenu;

  /// Width of [submenu] when opened.
  final double submenuWidth;

  /// Runs [onSelected] without dismissing the menu.
  final bool keepOpen;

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
  bool _listeningKeys = false;
  int _openGeneration = 0;

  /// Where to open, in the child's coordinates; null for under it.
  Offset? _at;

  OverlayEntry? _submenuEntry;
  int? _submenuIndex;
  bool _pointerInSubmenu = false;
  Timer? _submenuCloseTimer;

  bool get isOpen => _open;

  @override
  void dispose() {
    _submenuCloseTimer?.cancel();
    _removeSubmenuEntry();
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
    _closeSubmenu();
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
      if (_submenuEntry != null) {
        _closeSubmenu();
      } else {
        close();
      }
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
        if (!mounted || !_open || _openGeneration != generation) return;
        if (_submenuEntry != null) {
          _closeSubmenu();
        } else {
          close();
        }
      });
    }
    return false;
  }

  void close() {
    _closeSubmenu();
    if (!_open) return;
    _stopListeningKeys();
    setState(() => _open = false);
    FloatingRegistry.closePopover(this);
  }

  void _select(SidebarMenuItem item) {
    final action = item.onSelected;
    if (action == null) return;
    if (item.keepOpen) {
      action();
      if (mounted) setState(() {});
      _submenuEntry?.markNeedsBuild();
      return;
    }
    close();
    action();
  }

  void _openSubmenu(int index, SidebarMenuItem item, Rect anchorGlobal) {
    final builder = item.submenu;
    if (builder == null || !_open || !mounted) return;
    _submenuCloseTimer?.cancel();
    if (_submenuIndex == index && _submenuEntry != null) return;
    _removeSubmenuEntry();
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    _submenuIndex = index;
    _pointerInSubmenu = false;
    final entry = OverlayEntry(
      builder: (overlayContext) => _SubmenuOverlay(
        anchorGlobal: anchorGlobal,
        tapRegionGroupId: _tapRegion,
        width: item.submenuWidth,
        items: builder(),
        onHoverChanged: (hovered) {
          _pointerInSubmenu = hovered;
          if (hovered) _submenuCloseTimer?.cancel();
        },
        onSelect: _select,
      ),
    );
    _submenuEntry = entry;
    overlay.insert(entry);
    setState(() {});
  }

  void _scheduleCloseSubmenu() {
    if (_submenuEntry == null) return;
    _submenuCloseTimer?.cancel();
    _submenuCloseTimer = Timer(const Duration(milliseconds: 140), () {
      if (!_pointerInSubmenu) _closeSubmenu();
    });
  }

  void _closeSubmenu() {
    _submenuCloseTimer?.cancel();
    final had = _submenuEntry != null || _submenuIndex != null;
    _removeSubmenuEntry();
    _submenuIndex = null;
    _pointerInSubmenu = false;
    if (had && mounted) setState(() {});
  }

  void _removeSubmenuEntry() {
    final entry = _submenuEntry;
    if (entry == null) return;
    _submenuEntry = null;
    entry
      ..remove()
      ..dispose();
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
    return _MenuSurface(
      width: widget.width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, item) in items.indexed)
            if (item.divider)
              const _MenuDivider()
            else
              _MenuRow(
                item: item,
                submenuOpen: _submenuIndex == index,
                onTap: (anchor) {
                  if (item.submenu != null) {
                    if (_submenuIndex == index) {
                      _closeSubmenu();
                    } else if (anchor != null) {
                      _openSubmenu(index, item, anchor);
                    }
                    return;
                  }
                  _select(item);
                },
                onHoverEnter: (anchor) {
                  if (item.submenu != null) {
                    if (anchor != null) _openSubmenu(index, item, anchor);
                  } else if (_submenuIndex != null) {
                    _scheduleCloseSubmenu();
                  }
                },
                onHoverExit: () {
                  if (item.submenu != null && _submenuIndex == index) {
                    _scheduleCloseSubmenu();
                  }
                },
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

class _SubmenuOverlay extends StatelessWidget {
  const _SubmenuOverlay({
    required this.anchorGlobal,
    required this.tapRegionGroupId,
    required this.width,
    required this.items,
    required this.onHoverChanged,
    required this.onSelect,
  });

  final Rect anchorGlobal;
  final Object tapRegionGroupId;
  final double width;
  final List<SidebarMenuItem> items;
  final ValueChanged<bool> onHoverChanged;
  final ValueChanged<SidebarMenuItem> onSelect;

  static const _maxHeight = 280.0;

  @override
  Widget build(BuildContext context) {
    final overlay = context.findAncestorRenderObjectOfType<RenderBox>();
    final origin = overlay != null && overlay.hasSize
        ? overlay.localToGlobal(Offset.zero)
        : Offset.zero;
    return CustomSingleChildLayout(
      delegate: _SubmenuLayoutDelegate(anchorGlobal.shift(-origin)),
      child: TapRegion(
        groupId: tapRegionGroupId,
        child: Material(
          type: MaterialType.transparency,
          child: MouseRegion(
            onEnter: (_) => onHoverChanged(true),
            onExit: (_) => onHoverChanged(false),
            child: _MenuSurface(
              width: width,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _maxHeight),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final item in items)
                        if (item.divider)
                          const _MenuDivider()
                        else
                          _MenuRow(item: item, onTap: (_) => onSelect(item)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SubmenuLayoutDelegate extends SingleChildLayoutDelegate {
  const _SubmenuLayoutDelegate(this.anchor);

  final Rect anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final bounds = FloatingLayer.boundsIn(constraints.biggest);
    return BoxConstraints.loose(bounds.size);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      computeFloatingPosition(
        anchor: anchor,
        size: childSize,
        bounds: FloatingLayer.boundsIn(size),
        placement: (side: FloatingSide.right, align: FloatingAlign.start),
        gap: 2,
      ).offset;

  @override
  bool shouldRelayout(_SubmenuLayoutDelegate oldDelegate) =>
      oldDelegate.anchor != anchor;
}

class _MenuRow extends StatefulWidget {
  const _MenuRow({
    required this.item,
    required this.onTap,
    this.submenuOpen = false,
    this.onHoverEnter,
    this.onHoverExit,
  });

  final SidebarMenuItem item;
  final ValueChanged<Rect?> onTap;
  final bool submenuOpen;
  final ValueChanged<Rect?>? onHoverEnter;
  final VoidCallback? onHoverExit;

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

  Rect? _globalRect() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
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
    final highlighted = _hovered || widget.submenuOpen;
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
        onEnter: (_) {
          setState(() => _hovered = true);
          widget.onHoverEnter?.call(_globalRect());
        },
        onExit: (_) {
          setState(() => _hovered = false);
          widget.onHoverExit?.call();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onTap(_globalRect()),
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
                  child:
                      item.title ??
                      Text(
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
                ] else if (item.submenu != null) ...[
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 15,
                    color: highlighted ? color : AppColors.textFaint,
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
