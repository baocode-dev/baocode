import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../chat/widgets/hover_builder.dart';
import '../../chat/widgets/scroll_edge_fade.dart';
import '../../chat/widgets/wheel_latch.dart';
import '../../ide/ide_hover.dart';
import '../../ide/ide_menu.dart';
import '../../ide/ide_spinning.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/codicons.dart';

/// A time to look at: the last of it, up to now.
enum UsageRange {
  hour,
  today,
  day,
  week,
  month,
  quarter,
  all;

  /// Where it starts, at [now]; null for all.
  DateTime? from(DateTime now) => switch (this) {
    hour => now.subtract(const Duration(hours: 1)),
    today => DateTime(now.year, now.month, now.day),
    day => now.subtract(const Duration(hours: 24)),
    week => DateTime(now.year, now.month, now.day - 6),
    month => DateTime(now.year, now.month, now.day - 29),
    quarter => DateTime(now.year, now.month, now.day - 89),
    all => null,
  };

  String label(BuildContext context) {
    final l10n = context.l10n;
    return switch (this) {
      hour => l10n.ustatRangeHour,
      today => l10n.ustatRangeToday,
      day => l10n.ustatRangeDay,
      week => l10n.ustatRangeWeek,
      month => l10n.ustatRangeMonth,
      quarter => l10n.ustatRangeQuarter,
      all => l10n.ustatRangeAll,
    };
  }
}

/// A filter's button: an icon, what is picked, a chevron; a click opens
/// its choices under it ([onTap], with where it is).
class UsageFilterChip extends StatelessWidget {
  const UsageFilterChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.tooltip,
    this.chevron = true,
  });

  final IconData icon;
  final String label;
  final void Function(Rect anchor) onTap;

  /// Something is picked (not all): its border and text stronger.
  final bool active;
  final String? tooltip;
  final bool chevron;

  Widget _surface(bool hovered, Widget child) => OpticalControlSurface(
    tier: active ? OpticalControlTier.chip : OpticalControlTier.menuTrigger,
    borderRadius: const BorderRadius.all(Radius.circular(13)),
    hovered: hovered,
    selected: active,
    softPillHover: true,
    height: 26,
    padding: const EdgeInsets.symmetric(horizontal: 9),
    fallbackDecoration: BoxDecoration(
      color: active
          ? AppColors.accent.withValues(alpha: 0.10)
          : hovered
          ? AppColors.hover
          : Colors.transparent,
      borderRadius: BorderRadius.circular(13),
      border: Border.all(
        color: active
            ? AppColors.accent.withValues(alpha: 0.55)
            : AppColors.border,
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final optical = ThemeSurfaceStyle.current != null;
    final chip = HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null) return;
          onTap(box.localToGlobal(Offset.zero) & box.size);
        },
        child: _surface(
          hovered,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 12,
                color: active
                    ? AppColors.accent
                    : optical && hovered
                    ? AppColors.textPrimary
                    : AppColors.textMuted,
              ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: optical && (active || hovered)
                        ? AppColors.textPrimary
                        : active
                        ? AppColors.text
                        : AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ),
              if (chevron) ...[
                const SizedBox(width: 3),
                Icon(
                  Codicons.chevronDown,
                  size: 11,
                  color: optical && hovered
                      ? AppColors.textMuted
                      : AppColors.textFaint,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return switch (tooltip) {
      final message? => IdeHover(message: message, child: chip),
      null => chip,
    };
  }
}

/// The time looked at: its presets in a menu, the one picked checked.
class UsageRangePicker extends StatelessWidget {
  const UsageRangePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.choices = UsageRange.values,
  });

  final UsageRange value;
  final ValueChanged<UsageRange> onChanged;
  final List<UsageRange> choices;

  @override
  Widget build(BuildContext context) => UsageFilterChip(
    icon: Codicons.calendar,
    label: value.label(context),
    active: true,
    onTap: (anchor) => unawaited(
      showIdeMenu(
        context,
        anchor: anchor,
        entries: [
          for (final range in choices)
            IdeMenuAction(
              range.label(context),
              checked: range == value,
              onSelected: () => onChanged(range),
            ),
        ],
      ),
    ),
  );
}

/// One of a filter's choices: its value, as shown, and a mark before it
/// (a series' color).
typedef UsageChoice<T> = ({T value, String label, Color? color});

/// A filter of several choices, any number of them picked (none: all):
/// a menu that stays open as they are checked, searched as it is typed
/// over where there are many.
class UsageMultiPicker<T> extends StatefulWidget {
  const UsageMultiPicker({
    super.key,
    required this.icon,
    required this.label,
    required this.choices,
    required this.selected,
    required this.onChanged,
  });

  final IconData icon;

  /// What it filters by (Model, Upstream…).
  final String label;
  final List<UsageChoice<T>> choices;
  final Set<T> selected;
  final ValueChanged<Set<T>> onChanged;

  @override
  State<UsageMultiPicker<T>> createState() => _UsageMultiPickerState<T>();
}

class _UsageMultiPickerState<T> extends State<UsageMultiPicker<T>> {
  late Set<T> _picked = {...widget.selected};

  @override
  void didUpdateWidget(UsageMultiPicker<T> old) {
    super.didUpdateWidget(old);
    _picked = {...widget.selected};
  }

  String _shown(BuildContext context) {
    final picked = widget.selected;
    if (picked.isEmpty) return '${widget.label}: ${context.l10n.ustatAll}';
    if (picked.length == 1) {
      final only = widget.choices
          .where((choice) => choice.value == picked.first)
          .firstOrNull;
      return '${widget.label}: ${only?.label ?? picked.first}';
    }
    return '${widget.label} · ${picked.length}';
  }

  Widget _dot(Color color) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  void _toggle(T value) {
    setState(() {
      if (!_picked.remove(value)) _picked.add(value);
    });
    widget.onChanged({..._picked});
  }

  @override
  Widget build(BuildContext context) => UsageFilterChip(
    icon: widget.icon,
    label: _shown(context),
    active: widget.selected.isNotEmpty,
    onTap: (anchor) => unawaited(
      showIdeMenu(
        context,
        anchor: anchor,
        speedSearch: widget.choices.length > 8,
        entries: [
          IdeMenuAction(
            context.l10n.ustatAll,
            keepOpen: true,
            checkedNow: () => _picked.isEmpty,
            onSelected: () {
              setState(_picked.clear);
              widget.onChanged(const {});
            },
          ),
          if (widget.choices.isNotEmpty) const IdeMenuSeparator(),
          for (final choice in widget.choices)
            IdeMenuAction(
              choice.label,
              icon: switch (choice.color) {
                final color? => Center(child: _dot(color)),
                null => null,
              },
              keepOpen: true,
              checkedNow: () => _picked.contains(choice.value),
              onSelected: () => _toggle(choice.value),
            ),
        ],
      ),
    ),
  );
}

/// One of a few, side by side in a track: the one picked raised.
class UsageSegmented<T> extends StatelessWidget {
  const UsageSegmented({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
    this.dense = false,
  });

  final T value;
  final List<({T value, String label})> segments;
  final ValueChanged<T> onChanged;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(dense ? 11 : 13);
    return OpticalControlSurface.segmentedTrack(
      borderRadius: radius,
      height: dense ? 22 : 26,
      padding: const EdgeInsets.all(2),
      fallbackDecoration: BoxDecoration(
        color: AppColors.hover,
        borderRadius: radius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final segment in segments)
            _Segment(
              label: segment.label,
              selected: segment.value == value,
              dense: dense,
              onTap: () => onChanged(segment.value),
            ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.selected,
    required this.dense,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool dense;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(dense ? 9 : 11);
    return Semantics(
      button: true,
      selected: selected,
      child: HoverBuilder(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: OpticalControlSurface.segmentedItem(
            selected: selected,
            hovered: hovered,
            borderRadius: radius,
            padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 10),
            alignment: Alignment.center,
            fallbackDecoration: BoxDecoration(
              color: selected ? AppColors.surfaceRaised : Colors.transparent,
              borderRadius: radius,
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected || hovered
                    ? AppColors.text
                    : AppColors.textMuted,
                fontSize: dense ? 11 : 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The filters, in one row above what they scope (wrapping where it is
/// narrow); [trailing] at its end.
class UsageFilterBar extends StatelessWidget {
  const UsageFilterBar({
    super.key,
    required this.children,
    this.trailing = const [],
  });

  final List<Widget> children;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: children)),
      if (trailing.isNotEmpty) ...[
        const SizedBox(width: 8),
        Row(mainAxisSize: MainAxisSize.min, children: trailing),
      ],
    ],
  );
}

/// A small round button with an icon: refreshing, resetting the filters.
class UsageIconButton extends StatefulWidget {
  const UsageIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.spinning = false,
    this.spinOnTap,
  });

  final IconData icon;
  final String tooltip;
  final FutureOr<void> Function()? onPressed;
  final bool spinning;
  final bool? spinOnTap;

  @override
  State<UsageIconButton> createState() => _UsageIconButtonState();
}

class _UsageIconButtonState extends State<UsageIconButton> {
  bool _running = false;
  int _spinTrigger = 0;
  bool _hasSpun = false;

  bool get _spinOnTap =>
      widget.spinOnTap ?? IdeRefreshSpin.isRefreshIcon(widget.icon);

  void _handleTap() {
    final handler = widget.onPressed;
    if (handler == null || _running) return;
    if (!_spinOnTap) {
      final result = handler();
      if (result is Future<void>) unawaited(result);
      return;
    }
    final result = handler();
    if (!mounted) return;
    if (result is Future<void>) {
      setState(() {
        _running = true;
        _hasSpun = true;
        _spinTrigger++;
      });
      unawaited(_track(result));
    } else {
      setState(() {
        _hasSpun = true;
        _spinTrigger++;
      });
    }
  }

  Future<void> _track(Future<void> future) async {
    try {
      await future;
    } finally {
      if (mounted) {
        setState(() => _running = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final spinning = widget.spinning || _running;
    if (spinning) _hasSpun = true;
    final enabled = widget.onPressed != null && !_running;
    final rawIcon = Icon(
      widget.icon,
      size: 14,
      color: enabled || spinning ? AppColors.textMuted : AppColors.textFaint,
    );
    final childIcon = _spinOnTap || _hasSpun
        ? IdeRefreshSpin(
            spinning: spinning,
            trigger: _spinTrigger,
            child: rawIcon,
          )
        : rawIcon;
    return IdeHover(
      message: widget.tooltip,
      child: HoverBuilder(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? _handleTap : null,
          child: OpticalControlSurface(
            tier: OpticalControlTier.ghost,
            hovered: hovered && enabled,
            enabled: enabled,
            width: 26,
            height: 26,
            alignment: Alignment.center,
            borderRadius: BorderRadius.circular(13),
            fallbackDecoration: BoxDecoration(
              color: hovered && enabled ? AppColors.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(13),
            ),
            child: childIcon,
          ),
        ),
      ),
    );
  }
}

/// One of a [UsageTabs]': its value, its name, a count after it, a mark
/// before it.
typedef UsageTab<T> = ({T value, String label, String? count, Color? color});

/// Views of one thing side by side, the one looked at raised: the main
/// agent's and each subagent's, as a conversation switches between them.
/// Wraps where there are more than fit; with [collapsedRows], folds past
/// that many rows behind an expand button (keeping the selected tab visible)
/// and opens into a bounded scroll area when [expandedMaxHeight] is set.
class UsageTabs<T> extends StatefulWidget {
  const UsageTabs({
    super.key,
    required this.tabs,
    required this.value,
    required this.onChanged,
    this.collapsedRows,
    this.expandedMaxHeight,
    this.moreLabel,
    this.lessLabel,
  }) : assert(collapsedRows == null || collapsedRows > 0);

  final List<UsageTab<T>> tabs;
  final T value;
  final ValueChanged<T> onChanged;

  /// When set, folds overflow past this many rows until expanded.
  final int? collapsedRows;

  /// Caps the expanded height so many tabs scroll in place without pushing
  /// the chart below out of view.
  final double? expandedMaxHeight;

  final String Function(int count)? moreLabel;
  final String? lessLabel;

  @override
  State<UsageTabs<T>> createState() => _UsageTabsState<T>();
}

class _UsageTabsState<T> extends State<UsageTabs<T>> {
  bool _expanded = false;
  ScrollController? _scrollController;

  ScrollController get _controller => _scrollController ??= ScrollController();

  @override
  void didUpdateWidget(UsageTabs<T> old) {
    super.didUpdateWidget(old);
    final rows = widget.collapsedRows;
    if (_expanded && (rows == null || widget.tabs.length <= rows)) {
      _expanded = false;
    }
  }

  @override
  void dispose() {
    _scrollController?.dispose();
    super.dispose();
  }

  Widget _tabWidget(UsageTab<T> tab) => _Tab<T>(
    key: ValueKey(tab.value),
    tab: tab,
    selected: tab.value == widget.value,
    onTap: () => widget.onChanged(tab.value),
  );

  @override
  Widget build(BuildContext context) {
    final rows = widget.collapsedRows;
    final tabs = widget.tabs;
    if (rows == null || tabs.length <= rows) {
      return Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [for (final tab in tabs) _tabWidget(tab)],
      );
    }

    if (!_expanded) {
      // Build only enough tabs to fill even an ultra-wide screen across
      // [rows] rows, plus the selected tab if it sits further down.
      final candidateLimit = rows * 24;
      final naturalCount = math.min(tabs.length, candidateLimit);
      final selectedIndex = tabs.indexWhere((t) => t.value == widget.value);
      final appendSelected = selectedIndex >= naturalCount;
      final pinnedIndex = selectedIndex < 0
          ? null
          : appendSelected
          ? naturalCount
          : selectedIndex;
      final moreText = widget.moreLabel?.call(tabs.length) ?? '+${tabs.length}';
      return _CollapsedTabsWrap(
        maxRows: rows,
        spacing: 4,
        runSpacing: 4,
        naturalCount: naturalCount,
        hasOmitted: tabs.length > naturalCount,
        pinnedIndex: pinnedIndex,
        children: [
          for (var i = 0; i < naturalCount; i++) _tabWidget(tabs[i]),
          if (appendSelected) _tabWidget(tabs[selectedIndex]),
          _TabsToggle(
            label: moreText,
            icon: Codicons.chevronDown,
            onTap: () => setState(() => _expanded = true),
          ),
        ],
      );
    }

    final wrap = Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [for (final tab in tabs) _tabWidget(tab)],
    );
    final Widget body;
    if (widget.expandedMaxHeight case final maxHeight?) {
      final controller = _controller;
      body = LayoutBuilder(
        builder: (context, constraints) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: HoverBuilder(
            builder: (context, hovered) => Scrollbar(
              controller: controller,
              thumbVisibility: hovered,
              child: ScrollEdgeFade(
                fadeLength: 16,
                child: SingleChildScrollView(
                  controller: controller,
                  primary: false,
                  child: WheelLatch(
                    child: constraints.hasBoundedWidth
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: constraints.maxWidth,
                            ),
                            child: wrap,
                          )
                        : wrap,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      body = wrap;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        body,
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: _TabsToggle(
            label: widget.lessLabel ?? '−',
            icon: Codicons.chevronUp,
            onTap: () {
              if (_scrollController?.hasClients ?? false) {
                _scrollController!.jumpTo(0);
              }
              setState(() => _expanded = false);
            },
          ),
        ),
      ],
    );
  }
}

class _TabsToggle extends StatelessWidget {
  const _TabsToggle({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: OpticalControlSurface(
          tier: OpticalControlTier.ghost,
          borderRadius: const BorderRadius.all(Radius.circular(6)),
          hovered: hovered,
          softPillHover: true,
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          fallbackDecoration: BoxDecoration(
            color: hovered ? AppColors.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hovered
                        ? (ThemeSurfaceStyle.current != null
                              ? AppColors.textPrimary
                              : AppColors.text)
                        : AppColors.textMuted,
                    fontSize: 11.5,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              Icon(
                icon,
                size: 11,
                color: hovered ? AppColors.textMuted : AppColors.textFaint,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CollapsedTabsParentData extends ContainerBoxParentData<RenderBox> {
  bool visible = false;
}

/// Lays out candidate tab chips in up to [maxRows] rows; if they overflow
/// (or [hasOmitted] is true), reserves space on the last row for the trailing
/// expand toggle and ensures [pinnedIndex] stays visible.
class _CollapsedTabsWrap extends MultiChildRenderObjectWidget {
  const _CollapsedTabsWrap({
    required this.maxRows,
    required this.spacing,
    required this.runSpacing,
    required this.naturalCount,
    required this.hasOmitted,
    required this.pinnedIndex,
    required super.children,
  });

  final int maxRows;
  final double spacing;
  final double runSpacing;
  final int naturalCount;
  final bool hasOmitted;
  final int? pinnedIndex;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCollapsedTabs(
    maxRows,
    spacing,
    runSpacing,
    naturalCount,
    hasOmitted,
    pinnedIndex,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderCollapsedTabs renderObject,
  ) {
    renderObject
      ..maxRows = maxRows
      ..spacing = spacing
      ..runSpacing = runSpacing
      ..naturalCount = naturalCount
      ..hasOmitted = hasOmitted
      ..pinnedIndex = pinnedIndex;
  }
}

class _RenderCollapsedTabs extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CollapsedTabsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CollapsedTabsParentData> {
  _RenderCollapsedTabs(
    this._maxRows,
    this._spacing,
    this._runSpacing,
    this._naturalCount,
    this._hasOmitted,
    this._pinnedIndex,
  );

  int _maxRows;
  set maxRows(int value) {
    if (_maxRows == value) return;
    _maxRows = value;
    markNeedsLayout();
  }

  double _spacing;
  set spacing(double value) {
    if (_spacing == value) return;
    _spacing = value;
    markNeedsLayout();
  }

  double _runSpacing;
  set runSpacing(double value) {
    if (_runSpacing == value) return;
    _runSpacing = value;
    markNeedsLayout();
  }

  int _naturalCount;
  set naturalCount(int value) {
    if (_naturalCount == value) return;
    _naturalCount = value;
    markNeedsLayout();
  }

  bool _hasOmitted;
  set hasOmitted(bool value) {
    if (_hasOmitted == value) return;
    _hasOmitted = value;
    markNeedsLayout();
  }

  int? _pinnedIndex;
  set pinnedIndex(int? value) {
    if (_pinnedIndex == value) return;
    _pinnedIndex = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CollapsedTabsParentData) {
      child.parentData = _CollapsedTabsParentData();
    }
  }

  ({Map<int, Offset> placed, Offset toggleOffset, double width, double height})
  _pack({
    required List<RenderBox> tabs,
    required List<int> order,
    required double maxWidth,
    required Size toggleSize,
  }) {
    var row = 0;
    var x = 0.0;
    var y = 0.0;
    var rowHeight = 0.0;
    var maxUsedWidth = 0.0;
    final placed = <int, Offset>{};

    for (final index in order) {
      final size = tabs[index].size;
      final w = size.width;
      final h = size.height;
      var nextX = x == 0 ? w : x + _spacing + w;
      if (x > 0 && nextX > maxWidth) {
        if (row + 1 >= _maxRows) break;
        row++;
        y += rowHeight + _runSpacing;
        x = 0;
        rowHeight = 0;
        nextX = w;
      }
      if (row == _maxRows - 1) {
        final neededWithToggle = nextX + _spacing + toggleSize.width;
        if (neededWithToggle > maxWidth && placed.isNotEmpty) {
          break;
        }
      }
      final offsetX = x == 0 ? 0.0 : x + _spacing;
      placed[index] = Offset(offsetX, y);
      x = offsetX + w;
      if (h > rowHeight) rowHeight = h;
      if (x > maxUsedWidth) maxUsedWidth = x;
      if (row == _maxRows - 1 && x + _spacing + toggleSize.width > maxWidth) {
        break;
      }
    }

    var toggleX = x == 0 ? 0.0 : x + _spacing;
    if (x > 0 && toggleX + toggleSize.width > maxWidth) {
      y += rowHeight + _runSpacing;
      toggleX = 0;
      rowHeight = toggleSize.height;
    } else if (toggleSize.height > rowHeight) {
      rowHeight = toggleSize.height;
    }
    final toggleOffset = Offset(
      toggleX,
      y + (rowHeight - toggleSize.height) / 2,
    );
    final endX = toggleX + toggleSize.width;
    if (endX > maxUsedWidth) maxUsedWidth = endX;
    return (
      placed: placed,
      toggleOffset: toggleOffset,
      width: maxUsedWidth,
      height: y + rowHeight,
    );
  }

  @override
  void performLayout() {
    if (childCount == 0) {
      size = constraints.smallest;
      return;
    }
    final all = <RenderBox>[];
    for (var child = firstChild; child != null; child = childAfter(child)) {
      all.add(child);
    }
    final toggle = all.last;
    final tabs = all.sublist(0, all.length - 1);
    final maxWidth = constraints.maxWidth;
    final childConstraints = BoxConstraints(maxWidth: maxWidth);
    for (final child in all) {
      child.layout(childConstraints, parentUsesSize: true);
      (child.parentData! as _CollapsedTabsParentData)
        ..visible = false
        ..offset = Offset.zero;
    }

    final naturalCount = math.min(_naturalCount, tabs.length);

    // Unbounded width: lay everything on a single line without folding.
    if (!maxWidth.isFinite) {
      var x = 0.0;
      var height = 0.0;
      for (var i = 0; i < naturalCount; i++) {
        final child = tabs[i];
        final data = child.parentData! as _CollapsedTabsParentData;
        data
          ..visible = true
          ..offset = Offset(x, 0);
        x += child.size.width + _spacing;
        if (child.size.height > height) height = child.size.height;
      }
      final width = naturalCount == 0 ? 0.0 : x - _spacing;
      size = constraints.constrain(Size(width, height));
      return;
    }

    // Check whether all tabs already fit within [_maxRows] without folding.
    if (!_hasOmitted) {
      var row = 0;
      var x = 0.0;
      var y = 0.0;
      var rowHeight = 0.0;
      var maxUsedWidth = 0.0;
      final offsets = <Offset>[];
      var fits = true;
      for (var i = 0; i < naturalCount; i++) {
        final s = tabs[i].size;
        var offsetX = x == 0 ? 0.0 : x + _spacing;
        if (x > 0 && offsetX + s.width > maxWidth) {
          row++;
          if (row >= _maxRows) {
            fits = false;
            break;
          }
          y += rowHeight + _runSpacing;
          x = 0;
          rowHeight = 0;
          offsetX = 0;
        }
        offsets.add(Offset(offsetX, y));
        x = offsetX + s.width;
        if (s.height > rowHeight) rowHeight = s.height;
        if (x > maxUsedWidth) maxUsedWidth = x;
      }
      if (fits) {
        for (var i = 0; i < naturalCount; i++) {
          (tabs[i].parentData! as _CollapsedTabsParentData)
            ..visible = true
            ..offset = offsets[i];
        }
        size = constraints.constrain(Size(maxUsedWidth, y + rowHeight));
        return;
      }
    }

    final naturalOrder = [for (var i = 0; i < naturalCount; i++) i];
    var packed = _pack(
      tabs: tabs,
      order: naturalOrder,
      maxWidth: maxWidth,
      toggleSize: toggle.size,
    );

    // Keep the selected tab visible right after the first tab (main agent)
    // when folding would otherwise hide it.
    final pinned = _pinnedIndex;
    if (pinned != null &&
        pinned >= 0 &&
        pinned < tabs.length &&
        !packed.placed.containsKey(pinned)) {
      final pinnedOrder = <int>[
        if (naturalCount > 0 && pinned != 0) 0,
        pinned,
        for (var i = 0; i < naturalCount; i++)
          if (i != 0 && i != pinned) i,
      ];
      packed = _pack(
        tabs: tabs,
        order: pinnedOrder,
        maxWidth: maxWidth,
        toggleSize: toggle.size,
      );
      if (!packed.placed.containsKey(pinned)) {
        final leadOrder = <int>[
          pinned,
          for (var i = 0; i < naturalCount; i++)
            if (i != pinned) i,
        ];
        packed = _pack(
          tabs: tabs,
          order: leadOrder,
          maxWidth: maxWidth,
          toggleSize: toggle.size,
        );
      }
    }

    for (final MapEntry(key: index, value: offset) in packed.placed.entries) {
      (tabs[index].parentData! as _CollapsedTabsParentData)
        ..visible = true
        ..offset = offset;
    }
    (toggle.parentData! as _CollapsedTabsParentData)
      ..visible = true
      ..offset = packed.toggleOffset;
    size = constraints.constrain(Size(packed.width, packed.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final data = child.parentData! as _CollapsedTabsParentData;
      if (!data.visible) continue;
      context.paintChild(child, offset + data.offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (var child = lastChild; child != null; child = childBefore(child)) {
      final current = child;
      final data = current.parentData! as _CollapsedTabsParentData;
      if (!data.visible) continue;
      final hit = result.addWithPaintOffset(
        offset: data.offset,
        position: position,
        hitTest: (result, transformed) =>
            current.hitTest(result, position: transformed),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final data = child.parentData! as _CollapsedTabsParentData;
      if (data.visible) visitor(child);
    }
  }
}

class _Tab<T> extends StatelessWidget {
  const _Tab({
    super.key,
    required this.tab,
    required this.selected,
    required this.onTap,
  });

  final UsageTab<T> tab;
  final bool selected;
  final VoidCallback onTap;

  Widget _surface(bool hovered, Widget child) => OpticalControlSurface(
    tier: OpticalControlTier.chip,
    borderRadius: const BorderRadius.all(Radius.circular(6)),
    hovered: hovered,
    selected: selected,
    softPillHover: true,
    height: 24,
    padding: const EdgeInsets.symmetric(horizontal: 9),
    fallbackDecoration: BoxDecoration(
      color: selected
          ? AppColors.accent.withValues(alpha: 0.14)
          : hovered
          ? AppColors.hover
          : Colors.transparent,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(
        color: selected
            ? AppColors.accent.withValues(alpha: 0.5)
            : AppColors.border.withValues(alpha: AppColors.border.a * 0.6),
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: HoverBuilder(
      cursor: SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: _surface(
          hovered,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (tab.color case final color?) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected || hovered
                        ? (ThemeSurfaceStyle.current != null
                              ? AppColors.textPrimary
                              : AppColors.text)
                        : AppColors.textMuted,
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (tab.count case final count?) ...[
                const SizedBox(width: 5),
                Text(
                  count,
                  style: TextStyle(
                    color: AppColors.textFaint,
                    fontSize: 10.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
