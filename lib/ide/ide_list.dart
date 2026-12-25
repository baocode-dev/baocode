/*---------------------------------------------------------------------------------------------
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *  Licensed under the MIT License. See License.txt in the project root for license information.
 *--------------------------------------------------------------------------------------------*/

// What the side bar's lists share, as VS Code's list and tree draw them:
// 22px rows, hover and selection colors, a label with its description and
// decoration, actions shown on hover, count badges, and the keyboard's
// `list.*` commands.
//
// Adapted from VS Code 6a598d4a13031703d483d103c1d934a36ad27971:
// src/vs/base/browser/ui/list/list.css, iconLabel/iconlabel.css,
// countBadge/countBadge.css with Modern UI's (contrib/modernUI), the
// color theme's `list.*`, `badge.*` and `descriptionForeground` colors
// (platform/theme/browser/defaultStyles.ts `defaultListStyles`,
// `defaultCountBadgeStyles`), and
// src/vs/workbench/browser/actions/listCommands.ts ([IdeKeyboardList]).

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/islands.dart';
import 'ide_hover.dart';

/// The color theme's `list.*` and `badge.*` colors, the side bar's text
/// colors, and the lists' sizes.
abstract final class IdeListColors {
  /// The side bar's, which its lists are in.
  static Color get foreground => themeColors['sideBar.foreground'];
  static Color get description => themeColors['descriptionForeground'];
  static Color get hover => themeColors['list.hoverBackground'];
  static Color get hoverForeground => themeColors['list.hoverForeground'];
  static Color get activeSelection =>
      themeColors['list.activeSelectionBackground'];
  static Color get activeSelectionForeground =>
      themeColors['list.activeSelectionForeground'];
  static Color get inactiveSelection =>
      themeColors['list.inactiveSelectionBackground'];
  static Color get inactiveSelectionForeground =>
      themeColors['list.inactiveSelectionForeground'];
  static Color get focusOutline => themeColors['list.focusOutline'];
  static Color get highlight => themeColors['list.highlightForeground'];
  static Color get badgeBackground => themeColors['badge.background'];
  static Color get badgeForeground => themeColors['badge.foreground'];
  static Color get errorForeground => themeColors['list.errorForeground'];

  /// Outline for a selected row. When [focused] is false (a resting
  /// `keepSelectionActive` selection while keyboard focus is elsewhere), dark
  /// high-contrast ink outlines on light themes are softened to a crisp
  /// hairline (~1.8:1 over the sidebar) matching hand-tuned light themes like
  /// Bao Light instead of a permanent dark focus cage.
  static Color? selectionOutline({required bool focused}) {
    final colors = themeColors;
    final contrast = colors.get('contrastActiveBorder');
    final raw =
        colors.get('list.focusAndSelectionOutline') ??
        contrast ??
        colors.get('list.focusOutline');
    if (raw == null || focused || colors.highContrast || contrast != null) {
      return raw;
    }
    if (colors.dark) return raw;
    return _softenLightRestingOutline(raw, colors['sideBar.background']);
  }

  static Color _softenLightRestingOutline(Color outline, Color sideBarBg) {
    final bg = sideBarBg.withValues(alpha: 1);
    final effective = Color.alphaBlend(outline, bg);
    if (_contrastRatio(effective, bg) <= 2.15) return outline;

    final hsv = HSVColor.fromColor(outline);
    final Color base;
    if (hsv.saturation >= 0.65 && hsv.value < 0.88) {
      // Lift dark saturated ink (e.g. #005FB8) slightly so the hairline reads
      // as crisp sky blue rather than dusty navy.
      base = HSVColor.fromAHSV(
        1,
        hsv.hue,
        math.min(hsv.saturation, 0.90),
        0.88,
      ).toColor();
    } else {
      base = outline.withValues(alpha: 1);
    }

    var lo = 0.18;
    var hi = outline.a;
    for (var i = 0; i < 12; i++) {
      final mid = (lo + hi) * 0.5;
      final ratio = _contrastRatio(
        Color.alphaBlend(base.withValues(alpha: mid), bg),
        bg,
      );
      if (ratio > 1.80) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return base.withValues(alpha: (lo + hi) * 0.5);
  }

  static double _contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = la > lb ? la : lb;
    final lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// `workbench.tree.indent`.
  static const indent = 8.0;
  static const rowHeight = 22.0;

  /// Modern UI insets a pane's rows 4px each side, with rounded corners.
  static const inset = 4.0;
}

/// Shared focus, selected rows and range anchor for workbench lists.
class IdeListSelection<T> {
  T? focused;
  T? anchor;
  final Set<T> values = {};

  void select(T? item) {
    focused = anchor = item;
    values
      ..clear()
      ..addAll([?item]);
  }

  void toggle(T item) {
    focused = anchor = item;
    if (!values.remove(item)) values.add(item);
  }

  void range(T item, List<T> visible) {
    final to = visible.indexOf(item);
    if (to < 0) return;
    final anchored = anchor;
    var from = anchored == null ? -1 : visible.indexOf(anchored);
    if (from < 0) {
      from = to;
      anchor = item;
    }
    focused = item;
    values
      ..clear()
      ..addAll(visible.sublist(math.min(from, to), math.max(from, to) + 1));
  }

  void selectAll(List<T> visible) {
    if (visible.isEmpty) return;
    focused ??= visible.first;
    anchor ??= focused;
    values
      ..clear()
      ..addAll(visible);
  }
}

/// Navigation keys stay in a list when no command handles them.
final ideListNavigationKeys = {
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.home,
  LogicalKeyboardKey.end,
  LogicalKeyboardKey.pageDown,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
};

/// `.monaco-count-badge` in Modern UI: 10px, `padding: 4px 6px`, at least
/// 19px, round.
class IdeCountBadge extends StatelessWidget {
  const IdeCountBadge(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    // `contrastBorder`: high contrast themes only.
    final border = themeColors.get('contrastBorder');
    return Container(
      constraints: const BoxConstraints(minWidth: 19, minHeight: 19),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: IdeListColors.badgeBackground,
        border: border == null ? null : Border.all(color: border),
        borderRadius: BorderRadius.circular(10),
      ),
      // Its own size wherever it is (not the row's height), centered in
      // the minimum.
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          '$count',
          style: TextStyle(
            fontSize: 10,
            height: 1.1,
            color: IdeListColors.badgeForeground,
          ),
        ),
      ),
    );
  }
}

/// A count as the panel title's badge (`.monaco-count-badge` in a panel's
/// title): 16px, round, in `panelTitleBadge.*`, `99+` past 99. The change
/// groups' counts too, as the side panel's title shows them.
class IdeTitleBadge extends StatelessWidget {
  const IdeTitleBadge(this.count, {super.key});

  final int count;

  static String text(int count) => count > 99 ? '99+' : '$count';

  static const style = TextStyle(fontSize: 10, height: 1.2);

  @override
  Widget build(BuildContext context) => Center(
    widthFactor: 1,
    heightFactor: 1,
    child: Container(
      constraints: const BoxConstraints(minWidth: 16),
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: themeColors['panelTitleBadge.background'],
        borderRadius: BorderRadius.circular(8),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          text(count),
          style: style.copyWith(
            color: themeColors['panelTitleBadge.foreground'],
          ),
        ),
      ),
    ),
  );
}

/// A 22px row, inset and rounded as Modern UI's: hover and selection
/// backgrounds, a click (and a double click), a secondary click for its
/// context menu, and a [builder] told whether it is hovered (for actions
/// shown on hover).
class IdeListRow extends StatefulWidget {
  const IdeListRow({
    super.key,
    required this.builder,
    this.onTap,
    this.onDoubleTap,
    this.onContextMenu,
    this.selected = false,
    this.focusedItem,
    this.focused = false,
    this.keepSelectionActive = false,
    this.paintSelection = true,
    this.highlighted = false,
    this.enableHoverRim = true,
    this.height = IdeListColors.rowHeight,
    this.tooltip,
  });

  final Widget Function(BuildContext context, bool hovered) builder;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final ValueChanged<Offset>? onContextMenu;
  final bool selected;

  /// Whether it is the list's focused row, which the focus outline marks
  /// (upstream tells it from the selection); [selected] when null.
  final bool? focusedItem;

  /// Whether the list has focus: its selection is the active one.
  final bool focused;

  /// Keeps the active selection colors and outline when opening a row moves
  /// keyboard focus to its content.
  final bool keepSelectionActive;

  /// Whether this row paints its own selection fill and outline; false while
  /// a list's sliding selection highlight stands in for them.
  final bool paintSelection;

  /// Whether this row keeps its hover highlight even without the pointer over
  /// it (for example while its context menu is open).
  final bool highlighted;

  /// Whether this row tracks cursor specular refraction under optical themes.
  final bool enableHoverRim;
  final double height;
  final String? tooltip;

  @override
  State<IdeListRow> createState() => _IdeListRowState();
}

class _IdeListRowState extends State<IdeListRow> {
  bool _hover = false;

  /// When the last click was pressed: a second one soon after is a double
  /// click. (A double-tap recognizer would hold every click back until it
  /// knew.)
  Duration? _lastTap;
  Duration? _down;

  /// The row clicked last, of every list: a click on another row between
  /// two on this one makes them two clicks, not a double click.
  static _IdeListRowState? _lastTapped;

  void _tapped() {
    final now = _down;
    final last = _lastTap;
    final double =
        widget.onDoubleTap != null &&
        identical(_lastTapped, this) &&
        now != null &&
        last != null &&
        now - last <= kDoubleTapTimeout;
    _lastTap = double ? null : now;
    _lastTapped = double ? null : this;
    if (double) {
      widget.onDoubleTap!();
    } else {
      widget.onTap?.call();
    }
  }

  @override
  void deactivate() {
    _hover = false;
    super.deactivate();
  }

  @override
  void dispose() {
    if (identical(_lastTapped, this)) _lastTapped = null;
    super.dispose();
  }

  /// The row's outline (`listWidget.ts` `DefaultStyleController`): the
  /// focus outline on the focused selection (or [keepSelectionActive] rows),
  /// else high contrast themes' `contrastActiveBorder`.
  Color? get _outline {
    final colors = themeColors;
    final contrast = colors.get('contrastActiveBorder');
    final focusedItem = widget.focusedItem ?? widget.selected;
    if ((widget.focused && focusedItem) ||
        (widget.selected && widget.keepSelectionActive)) {
      if (!widget.paintSelection && widget.selected) return null;
      return widget.selected
          ? IdeListColors.selectionOutline(focused: widget.focused)
          : colors.get('list.focusOutline');
    }
    if (widget.selected) {
      if (!widget.paintSelection) return null;
      return contrast ??
          (focusedItem ? colors.get('list.inactiveFocusOutline') : null);
    }
    return (_hover || widget.highlighted) ? contrast : null;
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final active = _hover || widget.highlighted;
    final outline = _outline;
    final style = ThemeSurfaceStyle.current;
    // Rounder where the parts are islands (see [IslandStyle]).
    final radius = BorderRadius.circular(
      Islands.on(context) ? Islands.rowRadius : 4,
    );
    // Paint the outline over the row so the keyboard focus stays visible
    // without changing its layout.
    final focusBorder = outline == null
        ? null
        : ThemeSurfaceStyle.focusOutlineBorder(
            context,
            fallback: outline,
            selected: selected && widget.paintSelection,
          );
    final outlineDecoration = focusBorder == null
        ? null
        : BoxDecoration(borderRadius: radius, border: focusBorder);
    final Widget rowSurface;
    if (style != null) {
      final paintSel = selected && widget.paintSelection;
      final opticalRow = OpticalHoverRim(
        borderRadius: radius,
        selected: paintSel,
        enabled: widget.enableHoverRim && !themeColors.highContrast,
        showStaticRim: !paintSel && active,
        staticRimTopColor: !paintSel && active ? style.hoverRimTop : null,
        staticRimBottomColor: !paintSel && active ? style.hoverRimBottom : null,
        showLeftSelectionArc: paintSel,
        showLeftSelectionGlow: paintSel,
        showInnerTopHighlight: false,
        backgroundDuration: const Duration(milliseconds: 150),
        backgroundGradient: paintSel
            ? LinearGradient(
                colors: [style.selectedFillStart, style.selectedFillEnd],
              )
            : active
            ? LinearGradient(colors: [style.hoverFillStart, style.hoverFillEnd])
            : null,
        outsetShadows: null,
        child: widget.builder(context, _hover),
      );
      rowSurface = SizedBox(
        height: widget.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: IdeListColors.inset,
            vertical: 1.0,
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: outlineDecoration ?? const BoxDecoration(),
            child: opticalRow,
          ),
        ),
      );
    } else {
      rowSurface = Container(
        height: widget.height,
        margin: const EdgeInsets.symmetric(horizontal: IdeListColors.inset),
        decoration: BoxDecoration(
          borderRadius: radius,
          color: selected
              ? (widget.paintSelection
                    ? (widget.focused || widget.keepSelectionActive
                          ? IdeListColors.activeSelection
                          : IdeListColors.inactiveSelection)
                    : null)
              : active
              ? IdeListColors.hover
              : null,
        ),
        foregroundDecoration: outlineDecoration,
        child: widget.builder(context, _hover),
      );
    }
    final row = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons == kPrimaryButton) _down = event.timeStamp;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap == null && widget.onDoubleTap == null
              ? null
              : _tapped,
          onSecondaryTapUp: widget.onContextMenu == null
              ? null
              : (details) => widget.onContextMenu!(details.globalPosition),
          child: rowSurface,
        ),
      ),
    );
    final tooltip = widget.tooltip;
    // A list row's title: the workbench hover at the pointer.
    return tooltip == null
        ? row
        : IdeHover(message: tooltip, followMouse: true, child: row);
  }
}

/// A file's label: its name, then its [description] at 90% size in the
/// description color, with the [decoration] letter at the end
/// (`.monaco-icon-label::after`: 90%, bold, 75% opaque).
class IdeResourceLabel extends StatelessWidget {
  const IdeResourceLabel({
    super.key,
    required this.name,
    this.description,
    this.nameColor,
    this.strikeThrough = false,
    this.letter,
    this.letterColor,
    this.actions = const [],
  });

  final String name;
  final String? description;
  final Color? nameColor;
  final bool strikeThrough;
  final String? letter;
  final Color? letterColor;

  /// Shown before the letter (hover actions).
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    // `.strikethrough`: the name and the description are struck through.
    final strike = strikeThrough ? TextDecoration.lineThrough : null;
    return Row(
      children: [
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: name,
                  style: TextStyle(
                    color: nameColor ?? IdeListColors.foreground,
                    decoration: strike,
                    decorationColor: nameColor ?? IdeListColors.foreground,
                  ),
                ),
                if (description case final description?
                    when description.isNotEmpty) ...[
                  // The gap is not struck through.
                  const TextSpan(text: '  '),
                  TextSpan(
                    text: description,
                    style: TextStyle(
                      fontSize: 13 * .9,
                      color: IdeListColors.description,
                      decoration: strike,
                      decorationColor: IdeListColors.description,
                    ),
                  ),
                ],
              ],
            ),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13),
          ),
        ),
        ...actions,
        if (letter case final letter?)
          Padding(
            padding: const EdgeInsets.only(left: 5),
            child: SizedBox(
              width: 14,
              child: Text(
                letter,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13 * .9,
                  fontWeight: FontWeight.w600,
                  color: (letterColor ?? IdeListColors.foreground).withValues(
                    alpha: .75,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A list (or a two-level tree) the workbench's `list.*` commands move in
/// while its rows have the keyboard: upstream's `WorkbenchListFocusContextKey`
/// (`listFocus`), the `treeElement*` keys, and the commands of
/// src/vs/workbench/browser/actions/listCommands.ts (`list.focusDown`,
/// `list.select`, `list.expand`…), found from the primary focus.
///
/// Deviations: no type to filter; a list selecting more than one row says
/// so ([listSupportsMultiselect]), else its focused row is its selection.
mixin IdeKeyboardList<T extends StatefulWidget> on State<T> {
  /// Whether its rows have the keyboard (`listFocus`).
  bool get listHasFocus;

  int get listLength;

  /// The focused row; -1 when none is.
  int get listFocusedIndex;

  /// Focuses (and selects) the row at [index], and scrolls it into view.
  void listFocusAt(int index);

  /// How many rows a page moves.
  int get listPageSize => 10;

  /// `list.select` (Enter): opens the focused row, or a tree's parent row
  /// toggles.
  void listSelect();

  /// `list.toggleExpand` (Space): a tree's parent row toggles; a list's
  /// row is selected as by [listSelect].
  void listToggleExpand() => listSelect();

  /// `list.expand` (Right): a collapsed row expands, an expanded one
  /// focuses its first child.
  void listExpand() {}

  /// `list.collapse` (Left): an expanded row collapses, a child focuses its
  /// parent.
  void listCollapse() {}

  /// `list.collapseAll`.
  void listCollapseAll() {}

  /// `listSupportsMultiselect`: whether more than one row can be selected
  /// now, by [listExpandSelection] and [listSelectAll].
  bool get listSupportsMultiselect => false;

  /// `list.expandSelectionDown` (1) / `list.expandSelectionUp` (-1): the
  /// selection from the last row clicked to the next one.
  void listExpandSelection(int delta) {}

  /// `list.selectAll`.
  void listSelectAll() {}

  /// `listHasSelectionOrFocus`: whether [listClear] has a selection to
  /// clear (Escape).
  bool get listHasSelection => false;

  /// `list.clear`: selects nothing.
  void listClear() {}

  /// `treeElementCanCollapse`, `treeElementCanExpand`,
  /// `treeElementHasChild` and `treeElementHasParent` for the focused row.
  bool listTreeKey(String key) => false;

  /// `list.focusDown` / `list.focusUp` by [count] rows (negative: up), not
  /// around the ends (upstream `focusNext(n, loop: false)`); the first row
  /// when none is focused.
  void listFocusNext(int count) {
    final length = listLength;
    if (length == 0) return;
    final at = listFocusedIndex;
    listFocusAt(at < 0 ? 0 : (at + count).clamp(0, length - 1));
  }

  /// `list.focusPageDown` / `list.focusPageUp`.
  void listFocusPage(int direction) =>
      listFocusNext(direction * math.max(1, listPageSize - 1));

  void listFocusFirst() {
    if (listLength > 0) listFocusAt(0);
  }

  void listFocusLast() {
    if (listLength > 0) listFocusAt(listLength - 1);
  }
}

/// Scrolls [controller] so that the row at [index] of a list of
/// [rowHeight] rows, [top] below the list's start, shows (upstream
/// `list.reveal`).
void ideRevealRow(
  ScrollController controller,
  int index, {
  double rowHeight = IdeListColors.rowHeight,
  double top = 0,
}) {
  top += index * rowHeight;
  ideRevealRange(controller, top, top + rowHeight);
}

/// Reveals a variable-height row in the list's content coordinates.
void ideRevealRange(ScrollController controller, double top, double bottom) {
  if (!controller.hasClients) return;
  final position = controller.position;
  final double? target = top < position.pixels
      ? top
      : bottom > position.pixels + position.viewportDimension
      ? bottom - position.viewportDimension
      : null;
  if (target != null) {
    controller.jumpTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }
}

/// How many [rowHeight] rows [controller]'s view shows (a page).
int ideRowsPerPage(
  ScrollController controller, {
  double rowHeight = IdeListColors.rowHeight,
}) => controller.hasClients
    ? math.max(1, (controller.position.viewportDimension / rowHeight).floor())
    : 10;
