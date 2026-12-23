import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;

import '../ide/ide_modern_ui.dart';
import '../theme/app_theme.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/theme_surface_style.dart';
import '../theme/workbench_theme.dart';

/// The window's parts as islands: cards of the editor's color on the
/// window's own (`sideBar.background`), apart by a gap rather than a line.
/// What is about a part (its title, its pages' tabs, the branches under a
/// conversation) is on the window's color, outside its card.
abstract final class Islands {
  /// Between two cards, and between a card and the window's edge.
  static const gap = 6.0;

  /// A card's corners.
  static const radius = 16.0;

  /// What is on a card from its edges: its toolbar, its input, its
  /// buttons; the composer from the conversation's.
  static const inset = 12.0;

  /// The rows of a list on a card from its edges, the row's own padding
  /// inside that (a tree's, a picker's).
  static const listInset = 4.0;

  /// A list's row: its corners, in from the card's edges by [listInset].
  static const rowRadius = 6.0;

  /// An input, a button on a card: as high, their corners.
  static const controlHeight = 30.0;
  static const controlRadius = 8.0;

  /// A line on a card (between its parts, about what is raised on it):
  /// `panel.border`, lighter than the card's own outline.
  static Color get line => AppColors.border;

  /// The row along the window's foot, under the cards: a conversation's
  /// branch and its account's quota under its card, the IDE's status bar
  /// under the rest; as high in the agents' window and the IDE.
  static const belowHeight = 28.0;

  /// A card's outline: [AppColors.partBorder], the line the parts had
  /// between them, which stands out on either color.
  static Color get border => AppColors.partBorder;

  /// A segment's fill (a segmented control's, a card's flat tabs', List
  /// and Tree's): the one selected a list's inactive selection's, a hovered
  /// one a toolbar button's hover; no outline.
  static Color? segmentFill({required bool selected, required bool hovered}) =>
      selected
      ? themeColors['list.inactiveSelectionBackground']
      : hovered
      ? themeColors['toolbar.hoverBackground']
      : null;

  /// What a view paints behind it: nothing on a card (an [IslandSurface]
  /// over it: the card's color under it, the window's under its title),
  /// else [color].
  static Color underOr(BuildContext context, Color color) =>
      IslandSurface.colorOf(context) == null ? color : Colors.transparent;

  /// Whether the parts under [context] are islands: the agents' window's
  /// are, the IDE's not (see [IslandStyle]).
  static bool on(BuildContext context) => IslandStyle.of(context);

  /// A sash in a gap: nothing at rest, the gap's middle the IDE's
  /// `sash.hoverBorder` while dragged.
  static Widget sashLine({
    required bool dragging,
    required Axis axis,
  }) => Center(
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 100),
      width: axis == Axis.horizontal ? (dragging ? IdeModernUI.gap : 0) : null,
      height: axis == Axis.vertical ? (dragging ? IdeModernUI.gap : 0) : null,
      color: dragging ? IdeModernUI.sashHover : Colors.transparent,
    ),
  );
}

/// Whether the parts under it are islands ([on]), or flush and square with
/// a line between them, as before the islands: the IDE's are that way for
/// now, the agents' window's islands (see [IdeWorkbench.islands]).
class IslandStyle extends InheritedWidget {
  const IslandStyle({super.key, required this.on, required super.child});

  final bool on;

  /// Islands where nothing says otherwise.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IslandStyle>()?.on ?? true;

  @override
  bool updateShouldNotify(IslandStyle old) => old.on != on;
}

/// [child] on a card of [color], its corners rounded and cut: nothing of
/// it shows past them. Not islands ([IslandStyle]): of [color], square.
class Island extends StatelessWidget {
  const Island({
    super.key,
    required this.color,
    this.borderColor,
    this.topLeft = Islands.radius,
    this.cardLink,
    this.clipChild = true,
    required this.child,
  });

  final Color color;

  /// Its outline: [Islands.border] by default.
  final Color? borderColor;

  /// Its top left corner's radius: none under tabs flush with its left
  /// edge, the first of which goes straight down into it (see
  /// [IslandTab.atStart], [IslandCornerRadius]).
  final double topLeft;

  /// Link shared with the tabs directly above this card (see [IslandCorner])
  /// so the active tab aligns its optical top aura with the card and opens a
  /// gap in the card's top rim where the tab foot joins it.
  final IslandCardLink? cardLink;

  /// Whether [child] is clipped to the card's rounded corners. Set to `false`
  /// when [Island] only paints a background card behind an independently
  /// clipped foreground (e.g. [HeadedIsland]).
  final bool clipChild;
  final Widget child;

  static BorderRadius radiusOf({required double topLeft}) => BorderRadius.only(
    topLeft: Radius.circular(topLeft),
    topRight: const Radius.circular(Islands.radius),
    bottomLeft: const Radius.circular(Islands.radius),
    bottomRight: const Radius.circular(Islands.radius),
  );

  @override
  Widget build(BuildContext context) {
    if (!Islands.on(context)) return ColoredBox(color: color, child: child);
    final radius = radiusOf(topLeft: topLeft);
    final style = ThemeSurfaceStyle.current;
    if (style != null) {
      final hc = themeColors.highContrast;
      final hasSync = OpticalSyncScope.maybeOf(context) != null;
      final surface = OpticalHoverRim(
        scale: SpecularScale.surface,
        borderRadius: radius,
        enabled: !hc,
        showStaticRim: true,
        showTopHighlight: true,
        outsetShadows: hc ? null : style.islandShadows,
        syncWithScope: hasSync,
        topBorderGap: cardLink?.tabFoot,
        child: OpticalCardSurface(
          style: style,
          frosted: true,
          borderRadius: radius,
          clipChild: clipChild,
          child: child,
        ),
      );
      if (cardLink case final link?) {
        return _IslandCardBinder(link: link, child: surface);
      }
      return surface;
    }
    return DecoratedBox(
      // The outline over what is in it, at its edge.
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: borderColor ?? Islands.border),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(color: color, borderRadius: radius),
        child: clipChild
            ? OpticalRRectClip(borderRadius: radius, child: child)
            : child,
      ),
    );
  }
}

/// [tabs] on the window's color over [body]'s card, as a browser's: the
/// tab in front (an [IslandTab] [IslandTab.active]) one with the card,
/// over its outline; the card's top left corner square while that tab is
/// the first, flush with its edge (see [IslandCorner]).
class IslandTabbedCard extends StatefulWidget {
  const IslandTabbedCard({
    super.key,
    required this.tabs,
    required this.tabsHeight,
    required this.color,
    required this.body,
    this.card = true,
  });

  final Widget tabs;
  final double tabsHeight;
  final Color color;
  final Widget body;

  /// Whether [body] is put on a card: not when it is cards itself (the
  /// first along its top under the tabs, see [IslandCorner.of]).
  final bool card;

  @override
  State<IslandTabbedCard> createState() => _IslandTabbedCardState();
}

class _IslandTabbedCardState extends State<IslandTabbedCard> {
  final _link = IslandCardLink();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OpticalSyncScope(child: _buildCard());

  Widget _buildCard() => IslandCorner(
    square: _link.square,
    link: _link,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          top: widget.tabsHeight,
          child: widget.card
              ? IslandCornerRadius(
                  square: _link.square,
                  builder: (context, topLeft, body) => Island(
                    color: widget.color,
                    topLeft: topLeft,
                    cardLink: _link,
                    child: body!,
                  ),
                  child: widget.body,
                )
              : widget.body,
        ),
        // After the card: the tab in front covers its outline.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: widget.tabsHeight,
          child: widget.tabs,
        ),
      ],
    ),
  );
}

/// Shared geometry and top-rim gap link between a tabbed [Island] and the
/// active tab above it.
class IslandCardLink {
  final ValueNotifier<bool> square = ValueNotifier(false);
  final ValueNotifier<({double left, double right})?> tabFoot = ValueNotifier(
    null,
  );
  GlobalKey? _cardKey;
  Object? _footOwner;

  RenderBox? get cardBox {
    final ro = _cardKey?.currentContext?.findRenderObject();
    return ro is RenderBox && ro.attached && ro.hasSize ? ro : null;
  }

  void bindCard(GlobalKey key) => _cardKey = key;

  void unbindCard(GlobalKey key) {
    if (identical(_cardKey, key)) _cardKey = null;
  }

  void claimFoot(Object owner, ({double left, double right}) span) {
    _footOwner = owner;
    if (tabFoot.value != span) tabFoot.value = span;
  }

  void releaseFoot(Object owner) {
    if (!identical(_footOwner, owner)) return;
    _footOwner = null;
    try {
      tabFoot.value = null;
    } on FlutterError {
      // The card went with it.
    }
  }

  void dispose() {
    square.dispose();
    tabFoot.dispose();
  }
}

class _IslandCardBinder extends StatefulWidget {
  const _IslandCardBinder({required this.link, required this.child});

  final IslandCardLink link;
  final Widget child;

  @override
  State<_IslandCardBinder> createState() => _IslandCardBinderState();
}

class _IslandCardBinderState extends State<_IslandCardBinder> {
  final GlobalKey _key = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.link.bindCard(_key);
  }

  @override
  void didUpdateWidget(_IslandCardBinder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.link, widget.link)) {
      oldWidget.link.unbindCard(_key);
      widget.link.bindCard(_key);
    }
  }

  @override
  void dispose() {
    widget.link.unbindCard(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: _key, child: widget.child);
}

/// Whether the card under a strip of tabs has its top left corner square:
/// while the tab in front is the first, flush with the card's edge, its
/// side going straight down into the card's (see [IslandTab.atStart]).
/// That tab says so ([IslandCornerClaim]); the card listens.
class IslandCorner extends InheritedWidget {
  const IslandCorner({
    super.key,
    required this.square,
    this.link,
    required super.child,
  });

  final ValueNotifier<bool> square;
  final IslandCardLink? link;

  static ValueNotifier<bool>? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<IslandCorner>()?.square;

  static IslandCardLink? linkOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<IslandCorner>()?.link;

  @override
  bool updateShouldNotify(IslandCorner old) =>
      old.square != square || old.link != link;
}

/// [builder] given the top left corner's radius of the card under a strip
/// of tabs: [Islands.radius], none while [square] (see [IslandCorner]),
/// eased from one to the other.
class IslandCornerRadius extends StatelessWidget {
  const IslandCornerRadius({
    super.key,
    required this.square,
    required this.builder,
    this.child,
  });

  final ValueListenable<bool>? square;
  final Widget Function(BuildContext context, double topLeft, Widget? child)
  builder;
  final Widget? child;

  /// How long it takes to square or round, as the strip's edge moves (see
  /// [IslandTabsScrolled]).
  static const duration = Duration(milliseconds: 160);

  @override
  Widget build(BuildContext context) => switch (square) {
    final square? => ValueListenableBuilder<bool>(
      valueListenable: square,
      builder: (context, square, child) => TweenAnimationBuilder<double>(
        tween: Tween(end: square ? 0 : Islands.radius),
        duration: duration,
        curve: Curves.easeOut,
        builder: builder,
        child: child,
      ),
      child: child,
    ),
    null => builder(context, Islands.radius, child),
  };
}

/// Whether the strip of tabs over a card is scrolled from its start: its
/// first tab no longer flush with the card's edge (the card's corner then
/// rounded, the tabs hidden from where its rounding ends; see
/// [IslandTab.atStart]).
class IslandTabsScrolled extends InheritedWidget {
  const IslandTabsScrolled({
    super.key,
    required this.scrolled,
    required super.child,
  });

  final bool scrolled;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<IslandTabsScrolled>()
          ?.scrolled ??
      false;

  @override
  bool updateShouldNotify(IslandTabsScrolled old) => old.scrolled != scrolled;
}

/// Tells the card under it ([IslandCorner]) to square its top left corner
/// while [claim]s, after the frame (the card is built before it).
class IslandCornerClaim extends StatefulWidget {
  const IslandCornerClaim({
    super.key,
    required this.claim,
    required this.child,
  });

  final bool claim;
  final Widget child;

  @override
  State<IslandCornerClaim> createState() => _IslandCornerClaimState();
}

class _IslandCornerClaimState extends State<IslandCornerClaim> {
  ValueNotifier<bool>? _corner;
  bool _claimed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final corner = IslandCorner.of(context);
    if (!identical(corner, _corner)) {
      _release();
      _corner = corner;
    }
    _update();
  }

  @override
  void didUpdateWidget(IslandCornerClaim oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.claim != widget.claim) _update();
  }

  void _update() {
    final corner = _corner;
    if (corner == null || _claimed == widget.claim) return;
    _claimed = widget.claim;
    final claim = widget.claim;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Another claim since: that one's stands.
      if (_claimed == claim && identical(_corner, corner)) {
        corner.value = claim;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _release() {
    final corner = _corner;
    if (corner == null || !_claimed) return;
    _claimed = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Disposed with it, unless another tab claimed it since.
      try {
        corner.value = false;
      } on FlutterError {
        // The card went with it.
      }
    });
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A tab of an [IslandTabbedCard]'s: in front ([active]), of the card's
/// [color], its top corners rounded and its foot flaring into the card's
/// edge; else on the window's color, its text lit while hovered. [builder]
/// has what is in it in [foreground]'s color.
class IslandTab extends StatefulWidget {
  const IslandTab({
    super.key,
    required this.active,
    required this.color,
    required this.onTap,
    required this.builder,
    this.atStart = false,
  });

  final bool active;

  /// Flush with the card's left edge: in front, its left side goes straight
  /// down into the card's, no foot flaring out there; the strip scrolled
  /// from its start ([IslandTabsScrolled]), no longer.
  final bool atStart;
  final Color color;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, Color foreground) builder;

  /// How far its foot flares out on either side, past its box.
  static const flare = 6.0;

  /// Its top corners.
  static const radius = 6.0;

  /// From the card's edge to the first tab: clear of the card's corner,
  /// its foot too.
  static const lead = 12.0;

  /// How high it is, at the foot of a row as high or higher (a strip of
  /// its own).
  static const height = 34.0;

  /// Above it in a row lower than [height] (the title bar's): it is that
  /// much lower than the row.
  static const headroom = 4.0;

  /// How high it is in a row [row] high: [height], or in a lower row, all
  /// of it but [headroom].
  static double heightIn(double row) =>
      row < height ? math.max(0.0, row - headroom) : height;

  /// In front, or hovered: `tab.activeForeground`; else
  /// `tab.inactiveForeground`.
  static Color foreground({required bool active, required bool hovered}) =>
      active || hovered
      ? themeColors['tab.activeForeground']
      : themeColors['tab.inactiveForeground'];

  @override
  State<IslandTab> createState() => _IslandTabState();
}

class _IslandTabState extends State<IslandTab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => IslandCornerClaim(
    // Scrolled from the start, no longer flush with the card's edge.
    claim: widget.atStart && widget.active && !IslandTabsScrolled.of(context),
    child: _tab(),
  );

  Widget _tab() => LayoutBuilder(
    builder: (context, constraints) => Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        height: IslandTab.heightIn(constraints.maxHeight),
        child: _box(),
      ),
    ),
  );

  Widget _surface(Widget label) {
    final style = ThemeSurfaceStyle.current;
    if (!widget.active) {
      return OpticalControlSurface(
        tier: OpticalControlTier.row,
        hovered: _hovered,
        margin: style != null ? const EdgeInsets.only(bottom: 3) : null,
        borderRadius: const BorderRadius.all(Radius.circular(IslandTab.radius)),
        child: label,
      );
    }
    return IslandActiveTabPaint(
      active: true,
      fill: style?.cardFrostedTop ?? widget.color,
      line: style?.tabActiveRimTop ?? Islands.border,
      lineBottom: style?.tabActiveRimBottom,
      flareLeft: !widget.atStart,
      topGlowCore: style?.tabTopGlowCore,
      topGlowFlank: style?.tabTopGlowFlank,
      topAuraColor: style?.cardTopAuraColor,
      specularPeak: style?.specularPeakColor,
      specularMid: style?.specularMidColor,
      child: label,
    );
  }

  Widget _box() => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: _surface(
        widget.builder(
          context,
          IslandTab.foreground(active: widget.active, hovered: _hovered),
        ),
      ),
    ),
  );
}

/// Paints an active island tab with [IslandTabShape], syncing its optical aura
/// and top-rim gap with the card below via [IslandCorner.linkOf].
class IslandActiveTabPaint extends StatefulWidget {
  const IslandActiveTabPaint({
    super.key,
    required this.active,
    required this.fill,
    required this.line,
    this.lineBottom,
    this.overhang = 1,
    this.flareLeft = true,
    this.topGlowCore,
    this.topGlowFlank,
    this.topAuraColor,
    this.specularPeak,
    this.specularMid,
    required this.child,
  });

  final bool active;
  final Color fill;
  final Color line;
  final Color? lineBottom;
  final double overhang;
  final bool flareLeft;
  final Color? topGlowCore;
  final Color? topGlowFlank;
  final Color? topAuraColor;
  final Color? specularPeak;
  final Color? specularMid;
  final Widget child;

  @override
  State<IslandActiveTabPaint> createState() => _IslandActiveTabPaintState();
}

class _TabSyncNotifier extends ChangeNotifier {
  void trigger() => notifyListeners();
}

class _IslandActiveTabPaintState extends State<IslandActiveTabPaint> {
  final GlobalKey _paintKey = GlobalKey();
  final _syncNotifier = _TabSyncNotifier();
  IslandCardLink? _link;
  OpticalSyncData? _sync;
  bool _syncHot = false;
  ({double left, double right})? _pendingFoot;
  bool _footScheduled = false;

  void _bindSync(OpticalSyncData? next) {
    if (identical(_sync, next)) return;
    _sync?.globalPointer.removeListener(_onSyncChange);
    _sync?.opacity.removeListener(_onSyncChange);
    _sync = next;
    _syncHot =
        next != null &&
        next.opacity.value > 0.001 &&
        next.globalPointer.value != null;
    next?.globalPointer.addListener(_onSyncChange);
    next?.opacity.addListener(_onSyncChange);
  }

  void _onSyncChange() {
    final sync = _sync;
    if (sync == null || !mounted || !widget.active) return;
    final op = sync.opacity.value;
    final gp = sync.globalPointer.value;
    if (op <= 0.001 || gp == null) {
      if (!_syncHot) return;
      _syncHot = false;
      _syncNotifier.trigger();
      return;
    }
    final ro = _paintKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return;
    final cur = ro.globalToLocal(gp);
    final sz = ro.size;
    // Specular radial glow radius is 190px; skip repaint outside dead-zone.
    const r = 194.0;
    final inRange =
        cur.dx >= -r &&
        cur.dx <= sz.width + r &&
        cur.dy >= -r &&
        cur.dy <= sz.height + r;
    if (!inRange && !_syncHot) return;
    _syncHot = inRange;
    _syncNotifier.trigger();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final link = IslandCorner.linkOf(context);
    if (!identical(link, _link)) {
      _releaseFoot();
      _link = link;
    }
    _bindSync(
      widget.active && widget.topAuraColor != null
          ? OpticalSyncScope.maybeOf(context)
          : null,
    );
  }

  @override
  void didUpdateWidget(IslandActiveTabPaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) _releaseFoot();
    if (!widget.active || widget.topAuraColor == null) {
      _staticCache.dispose();
    }
    if (widget.active != oldWidget.active ||
        widget.topAuraColor != oldWidget.topAuraColor) {
      _bindSync(
        widget.active && widget.topAuraColor != null
            ? OpticalSyncScope.maybeOf(context)
            : null,
      );
    }
  }

  final _staticCache = IslandTabStaticCache();

  @override
  void dispose() {
    _bindSync(null);
    _syncNotifier.dispose();
    _releaseFoot();
    _staticCache.dispose();
    super.dispose();
  }

  void _releaseFoot() {
    final link = _link;
    if (link == null) return;
    _pendingFoot = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      link.releaseFoot(this);
    });
  }

  Offset? _localSyncCursor(OpticalSyncData? sync) {
    final global = sync?.globalPointer.value;
    if (global == null) return null;
    final ro = _paintKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      return ro.globalToLocal(global);
    }
    return null;
  }

  ({double tabLeft, double cardTop, double cardWidth})? _resolveCard() {
    final tabBox = _paintKey.currentContext?.findRenderObject();
    final cardBox = _link?.cardBox;
    if (tabBox is! RenderBox || !tabBox.attached || !tabBox.hasSize) {
      return null;
    }
    if (cardBox == null) return null;
    final originInCard = tabBox.localToGlobal(Offset.zero, ancestor: cardBox);
    return (
      tabLeft: originInCard.dx,
      cardTop: -originInCard.dy,
      cardWidth: cardBox.size.width,
    );
  }

  void _reportFoot(double left, double right) {
    final link = _link;
    if (link == null || !widget.active) return;
    final span = (left: left, right: right);
    if (link.tabFoot.value == span && _pendingFoot == null) return;
    _pendingFoot = span;
    if (_footScheduled) return;
    _footScheduled = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _footScheduled = false;
        final next = _pendingFoot;
        _pendingFoot = null;
        if (mounted &&
            widget.active &&
            identical(_link, link) &&
            next != null) {
          link.claimFoot(this, next);
        }
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    final sync = _sync;
    final style = ThemeSurfaceStyle.current;
    final rimStroke = style == null
        ? 1.0
        : style.rimStrokeWidthFor(
            MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0,
          );
    return CustomPaint(
      key: _paintKey,
      painter: IslandTabShape(
        fill: widget.fill,
        line: widget.line,
        lineBottom: widget.lineBottom,
        rimStroke: rimStroke,
        overhang: widget.overhang,
        flareLeft: widget.flareLeft,
        topGlowCore: widget.topGlowCore,
        topGlowFlank: widget.topGlowFlank,
        topAuraColor: widget.topAuraColor,
        resolveCard: widget.topAuraColor != null ? _resolveCard : null,
        onFootMeasured: widget.topAuraColor != null ? _reportFoot : null,
        staticCache: widget.topAuraColor != null ? _staticCache : null,
        syncRepaint: sync != null ? _syncNotifier : null,
        resolveCursor: sync != null ? () => _localSyncCursor(sync) : null,
        resolveOpacity: sync != null ? () => sync.opacity.value : null,
        onSpecularPainted: sync != null ? () => _syncHot = true : null,
        specularPeak: widget.specularPeak,
        specularMid: widget.specularMid,
      ),
      child: widget.child,
    );
  }
}

typedef _TabCornerSeg = ({Path arc, Offset mid, double halfChord, bool isTop});

typedef _OpticalTabGeom = ({
  Path outline,
  Path shape,
  List<_TabCornerSeg> corners,
  double footLeft,
  double footRight,
  double footReach,
});

/// Per-active-tab cache for the static parts of [IslandTabShape] (base fill,
/// top radial aura, vertical rim stroke, top wrap glow, and corner AA) as a
/// single [ui.Picture]. During 60–120 Hz synchronized cursor specular tracking,
/// only the dynamic cursor specular stroke is rebuilt each frame.
class IslandTabStaticCache {
  ui.Picture? _picture;
  Object? _key;

  void draw(Canvas canvas, Object key, void Function(Canvas) record) {
    if (_picture == null || _key != key) {
      final rec = ui.PictureRecorder();
      final ui.Picture next;
      try {
        record(Canvas(rec));
        next = rec.endRecording();
      } catch (_) {
        try {
          rec.endRecording().dispose();
        } catch (_) {}
        rethrow;
      }
      _picture?.dispose();
      _picture = next;
      _key = key;
    }
    canvas.drawPicture(_picture!);
  }

  void dispose() {
    _picture?.dispose();
    _picture = null;
    _key = null;
  }
}

/// The tab in front: its box with rounded top corners, flaring at its foot
/// into the card under it; its outline along all but the foot, which
/// covers the card's own there ([overhang] under the box, where the card's
/// top is its foot; none where the card's outline is the box's last row).
class IslandTabShape extends CustomPainter {
  IslandTabShape({
    required this.fill,
    required this.line,
    this.seamCover,
    this.lineBottom,
    this.rimStroke = 1.0,
    this.overhang = 1,
    this.flareLeft = true,
    this.topGlowCore,
    this.topGlowFlank,
    this.topAuraColor,
    this.resolveCard,
    this.onFootMeasured,
    this.staticCache,
    Listenable? syncRepaint,
    this.resolveCursor,
    this.resolveOpacity,
    this.onSpecularPainted,
    this.specularPeak,
    this.specularMid,
  }) : super(repaint: syncRepaint);

  // Separate solid vs shader Paints so solid alpha never darkens shaders.
  static final _solidFillP = Paint();
  static final _shaderFillP = Paint();
  static final _solidStrokeP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  static final _shaderStrokeP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;
  static final _smoothAaStrokeP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.22);

  static final _pathCache =
      <(Size, bool, double), ({Path outline, Path shape})>{};
  static final _opticalPathCache =
      <(Size, bool, double, double), _OpticalTabGeom>{};

  static ({Path outline, Path shape}) _pathsFor(
    Size size,
    bool flareLeft,
    double overhang,
  ) {
    final key = (size, flareLeft, overhang);
    return _pathCache[key] ??= (() {
      if (_pathCache.length >= 16) _pathCache.clear();
      const r = IslandTab.radius;
      const f = IslandTab.flare;
      final w = size.width;
      final h = size.height;
      // Flush, its side half a pixel in: on the card's outline.
      final left = flareLeft ? 0.0 : .5;
      final outline = Path();
      if (flareLeft) {
        outline
          ..moveTo(-f, h)
          ..arcToPoint(
            Offset(0, h - f),
            radius: const Radius.circular(f),
            clockwise: false,
          );
      } else {
        outline.moveTo(left, h + overhang);
      }
      outline
        ..lineTo(left, r)
        ..arcToPoint(Offset(r, left), radius: Radius.circular(r - left))
        ..lineTo(w - r, 0)
        ..arcToPoint(Offset(w, r), radius: const Radius.circular(r))
        ..lineTo(w, h - f)
        ..arcToPoint(
          Offset(w + f, h),
          radius: const Radius.circular(f),
          clockwise: false,
        );
      // Down over the card's outline under it.
      final shape = Path.from(outline)
        ..lineTo(w + f, h + overhang)
        ..lineTo(flareLeft ? -f : 0, h + overhang)
        ..close();
      return (outline: outline, shape: shape);
    })();
  }

  static Offset _cubicMid(Offset p0, Offset c1, Offset c2, Offset p3) => Offset(
    0.125 * p0.dx + 0.375 * c1.dx + 0.375 * c2.dx + 0.125 * p3.dx,
    0.125 * p0.dy + 0.375 * c1.dy + 0.375 * c2.dy + 0.125 * p3.dy,
  );

  /// Stroke-aligned continuous-curvature tab geometry for optical surfaces so
  /// the outline stays collinear with the card's top rim (`seamY + rimHalf`)
  /// and left rim (`x = rimHalf`) with smooth anti-aliased corners and zero
  /// seam step.
  static _OpticalTabGeom _opticalPathsFor(
    Size size,
    bool flareLeft,
    double seamY,
    double rimHalf,
  ) {
    final key = (size, flareLeft, seamY, rimHalf);
    return _opticalPathCache[key] ??= (() {
      if (_opticalPathCache.length >= 16) _opticalPathCache.clear();
      const targetSpan = 7.5;
      const handleK = 0.635;
      const extraFoot = 2.0;
      final w = size.width;
      final sw = rimHalf * 2.0;
      final rimY = seamY + rimHalf;
      final maxSpanX = math.max(1.0, (w - sw) * 0.5);
      final maxSpanY = math.max(1.0, (rimY - rimHalf) * 0.5);
      final d = math.min(
        math.max(1.0, targetSpan - rimHalf),
        math.min(maxSpanX, maxSpanY),
      );
      final fd = math.min(math.max(1.0, targetSpan - rimHalf), maxSpanY);
      final ch = d * handleK;
      final fh = fd * handleK;
      final footLeft = rimHalf - fd - sw;
      final footRight = w - rimHalf + fd + sw;
      final corners = <_TabCornerSeg>[];
      final outline = Path();

      void addCubicCorner(
        Offset p0,
        Offset c1,
        Offset c2,
        Offset p3, {
        required bool isTop,
      }) {
        // Subdivide each continuous-curvature corner into 12 sub-pixel chords
        // so GPU stroke tessellation follows the exact curve instead of coarse
        // 3-segment chords at hairline widths.
        const steps = 12;
        final seg = Path()..moveTo(p0.dx, p0.dy);
        for (var i = 1; i <= steps; i++) {
          final t = i / steps;
          final u = 1.0 - t;
          final u2 = u * u;
          final t2 = t * t;
          final x =
              u2 * u * p0.dx +
              3 * u2 * t * c1.dx +
              3 * u * t2 * c2.dx +
              t2 * t * p3.dx;
          final y =
              u2 * u * p0.dy +
              3 * u2 * t * c1.dy +
              3 * u * t2 * c2.dy +
              t2 * t * p3.dy;
          outline.lineTo(x, y);
          seg.lineTo(x, y);
        }
        corners.add((
          arc: seg,
          mid: _cubicMid(p0, c1, c2, p3),
          halfChord: (p3 - p0).distance * 0.5,
          isTop: isTop,
        ));
      }

      if (flareLeft) {
        final bl0 = Offset(rimHalf - fd, rimY);
        final blC1 = Offset(rimHalf - fd + fh, rimY);
        final blC2 = Offset(rimHalf, rimY - fd + fh);
        final bl3 = Offset(rimHalf, rimY - fd);
        outline
          ..moveTo(footLeft - extraFoot, rimY)
          ..lineTo(bl0.dx, bl0.dy);
        addCubicCorner(bl0, blC1, blC2, bl3, isTop: false);
      } else {
        // Flush tab: stop exactly at seamY so the card's left rim continues
        // seamlessly from y = seamY downward without double-stroking.
        outline.moveTo(rimHalf, seamY);
      }

      final tl0 = Offset(rimHalf, rimHalf + d);
      final tlC1 = Offset(rimHalf, rimHalf + d - ch);
      final tlC2 = Offset(rimHalf + d - ch, rimHalf);
      final tl3 = Offset(rimHalf + d, rimHalf);
      outline.lineTo(tl0.dx, tl0.dy);
      addCubicCorner(tl0, tlC1, tlC2, tl3, isTop: true);

      final tr0 = Offset(w - rimHalf - d, rimHalf);
      final trC1 = Offset(w - rimHalf - d + ch, rimHalf);
      final trC2 = Offset(w - rimHalf, rimHalf + d - ch);
      final tr3 = Offset(w - rimHalf, rimHalf + d);
      outline.lineTo(tr0.dx, tr0.dy);
      addCubicCorner(tr0, trC1, trC2, tr3, isTop: true);

      final br0 = Offset(w - rimHalf, rimY - fd);
      final brC1 = Offset(w - rimHalf, rimY - fd + fh);
      final brC2 = Offset(w - rimHalf + fd - fh, rimY);
      final br3 = Offset(w - rimHalf + fd, rimY);
      outline.lineTo(br0.dx, br0.dy);
      addCubicCorner(br0, brC1, brC2, br3, isTop: false);
      outline.lineTo(footRight + extraFoot, rimY);

      final shape = Path.from(outline)
        ..lineTo(footRight + extraFoot, seamY)
        ..lineTo(flareLeft ? footLeft - extraFoot : 0.0, seamY)
        ..close();
      return (
        outline: outline,
        shape: shape,
        corners: corners,
        footLeft: footLeft,
        footRight: footRight,
        footReach: fd + sw + 1.0,
      );
    })();
  }

  final Color fill;
  final Color? seamCover;
  final Color line;
  final Color? lineBottom;
  final double rimStroke;
  final double overhang;

  /// Whether its foot flares out at the left too: not where the tab is
  /// flush with the card's edge, its side the card's there.
  final bool flareLeft;
  final Color? topGlowCore;
  final Color? topGlowFlank;
  final Color? topAuraColor;
  final ({double tabLeft, double cardTop, double cardWidth})? Function()?
  resolveCard;
  final void Function(double left, double right)? onFootMeasured;
  final IslandTabStaticCache? staticCache;
  final Offset? Function()? resolveCursor;
  final double Function()? resolveOpacity;
  final VoidCallback? onSpecularPainted;
  final Color? specularPeak;
  final Color? specularMid;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;
    const r = IslandTab.radius;
    final w = size.width;
    final h = size.height;
    final sw = topAuraColor != null ? rimStroke : 1.0;
    final rimHalf = sw * 0.5;
    final card = topAuraColor != null ? resolveCard?.call() : null;
    final seamY = topAuraColor != null
        ? (card?.cardTop ?? (overhang == 0 ? h - 1.0 : h))
        : h;
    final opticalGeom = topAuraColor != null
        ? _opticalPathsFor(size, flareLeft, seamY, rimHalf)
        : null;
    final legacyPaths = opticalGeom == null
        ? _pathsFor(size, flareLeft, overhang)
        : null;
    final outline = opticalGeom?.outline ?? legacyPaths!.outline;
    final shape = opticalGeom?.shape ?? legacyPaths!.shape;

    double? seamClipL;
    double? seamClipR;
    if (topAuraColor != null && card != null) {
      final geom = opticalGeom!;
      double snapPx(double v) => (v / sw).roundToDouble() * sw;
      final gL = flareLeft
          ? snapPx(card.tabLeft + geom.footLeft)
          : snapPx(card.tabLeft + sw);
      final gR = snapPx(card.tabLeft + geom.footRight);
      onFootMeasured?.call(gL, gR);
      seamClipL = flareLeft ? gL - card.tabLeft : -4.0;
      seamClipR = gR - card.tabLeft;
    }

    final clippedStroke =
        opticalGeom != null && seamClipL != null && seamClipR != null;
    final strokeEndY = topAuraColor != null ? seamY + rimHalf : h + overhang;
    // Slightly exceed 1.0 physical px on optical outlines so GPU stroke
    // tessellation uses analytic AA instead of hairline end-cap double-draws.
    final outlineSw = opticalGeom != null ? sw + 0.02 : sw;
    final join = opticalGeom != null ? StrokeJoin.round : StrokeJoin.miter;

    void paintStatic(Canvas c) {
      if (topAuraColor case final aura?) {
        final geom = opticalGeom!;
        // Keep the translucent tab fill strictly above the card's top edge so
        // it never double-composites over the frosted card surface.
        c
          ..save()
          ..clipRect(
            Rect.fromLTRB(
              seamClipL ?? -geom.footReach,
              0,
              seamClipR ?? (w + geom.footReach),
              seamY,
            ),
            doAntiAlias: false,
          );
        _solidFillP.color = fill;
        c.drawPath(shape, _solidFillP);
        // Paint the exact same top radial aura as OpticalCardSurface, aligned in
        // card coordinates so the tab and card fuse with zero color step.
        final cardW = card?.cardWidth ?? w;
        final cx = card != null ? cardW * 0.5 - card.tabLeft : w * 0.5;
        final cy = seamY - 28.0;
        final rx = math.max(cardW * 0.66, 160.0);
        const ry = 170.0;
        final clear = aura.withValues(alpha: 0.0);
        final auraShader = createEllipticRadialShader(
          Offset(cx, cy),
          rx,
          ry,
          [aura, clear, clear],
          const [0.0, 0.74, 1.0],
        );
        _shaderFillP.shader = auraShader;
        try {
          c.drawPath(shape, _shaderFillP);
        } finally {
          _shaderFillP.shader = null;
          auraShader.dispose();
        }
        c.restore();
      } else {
        _solidFillP.color = fill;
        c.drawPath(shape, _solidFillP);
        if (seamCover != null && w > 4) {
          _solidFillP.color = seamCover!;
          c.drawRect(
            Rect.fromLTRB(1.0, h - 0.5, w - 1.0, h + overhang + 0.5),
            _solidFillP,
          );
        }
      }
      if (clippedStroke) {
        c
          ..save()
          ..clipRect(
            Rect.fromLTRB(seamClipL!, -4.0, seamClipR!, seamY + 4.0),
            doAntiAlias: false,
          );
      }
      _solidStrokeP
        ..strokeWidth = outlineSw
        ..strokeJoin = join;
      _shaderStrokeP
        ..strokeWidth = outlineSw
        ..strokeJoin = join;
      if (lineBottom != null) {
        final lineShader = ui.Gradient.linear(
          Offset.zero,
          Offset(0, strokeEndY),
          [line, lineBottom!],
        );
        _shaderStrokeP.shader = lineShader;
        try {
          c.drawPath(outline, _shaderStrokeP);
        } finally {
          _shaderStrokeP.shader = null;
          lineShader.dispose();
        }
      } else {
        _solidStrokeP.color = line;
        c.drawPath(outline, _solidStrokeP);
      }
      if (opticalGeom != null &&
          topGlowCore != null &&
          topGlowFlank != null &&
          w > r * 2 + 8) {
        // Smooth cosine-squared top glow that wraps naturally into the top
        // corners and upper vertical edges with zero tangent drop.
        const stops = [0.0, 0.16, 0.33, 0.50, 0.68, 0.85, 1.0];
        final coreA = topGlowCore!.a * 0.78;
        final flankA = topGlowFlank!.a;
        final glowColors = <Color>[
          for (final t in stops)
            (() {
              final cs = math.cos(t * math.pi * 0.5);
              final env = cs * cs;
              final hue = Color.lerp(
                topGlowCore!,
                topGlowFlank!,
                (t * 1.15).clamp(0.0, 1.0),
              )!;
              final peakA = ui.lerpDouble(coreA, flankA * 1.35, t)!;
              return hue.withValues(alpha: (peakA * env).clamp(0.0, 1.0));
            })(),
        ];
        final wrapShader = createEllipticRadialShader(
          Offset(w * 0.5, rimHalf),
          math.max(1.0, (w - sw) * 0.66),
          18.0,
          glowColors,
          stops,
        );
        _shaderStrokeP.shader = wrapShader;
        try {
          c.drawPath(outline, _shaderStrokeP);
        } finally {
          _shaderStrokeP.shader = null;
          wrapShader.dispose();
        }
        // Corner-only subtle sub-pixel AA feather fading to 0 before every
        // tangent so straight rims stay 1px crisp while curved arcs stay smooth.
        _smoothAaStrokeP.strokeWidth = sw * 1.40;
        for (final seg in opticalGeom.corners) {
          final base = seg.isTop
              ? Color.alphaBlend(topGlowFlank!.withValues(alpha: 0.14), line)
              : (lineBottom ?? line);
          final aPeak = (base.a * (seg.isTop ? 0.28 : 0.22)).clamp(0.0, 1.0);
          final aaShader = ui.Gradient.radial(
            seg.mid,
            math.max(1.0, seg.halfChord * 0.92),
            [
              base.withValues(alpha: aPeak),
              base.withValues(alpha: aPeak * 0.55),
              base.withValues(alpha: 0.0),
            ],
            const [0.0, 0.52, 1.0],
          );
          _smoothAaStrokeP.shader = aaShader;
          try {
            c.drawPath(seg.arc, _smoothAaStrokeP);
          } finally {
            _smoothAaStrokeP.shader = null;
            aaShader.dispose();
          }
        }
      } else if (topGlowCore != null && topGlowFlank != null && w > r * 2 + 8) {
        final topGlowShader = ui.Gradient.linear(
          Offset(r, rimHalf),
          Offset(w - r, rimHalf),
          [
            const Color(0x00FFFFFF),
            topGlowFlank!,
            topGlowCore!,
            topGlowFlank!,
            const Color(0x00FFFFFF),
          ],
          const [0.0, 0.22, 0.50, 0.78, 1.0],
        );
        _shaderStrokeP.shader = topGlowShader;
        try {
          c.drawLine(
            Offset(r, rimHalf),
            Offset(w - r, rimHalf),
            _shaderStrokeP,
          );
        } finally {
          _shaderStrokeP.shader = null;
          topGlowShader.dispose();
        }
      }
      if (clippedStroke) {
        c.restore();
      }
    }

    if (staticCache case final cache?) {
      final cacheKey = (
        w,
        h,
        sw,
        overhang,
        flareLeft,
        seamY,
        card?.tabLeft,
        card?.cardWidth,
        seamClipL,
        seamClipR,
        fill.toARGB32(),
        seamCover?.toARGB32(),
        line.toARGB32(),
        lineBottom?.toARGB32(),
        topAuraColor?.toARGB32(),
        topGlowCore?.toARGB32(),
        topGlowFlank?.toARGB32(),
      );
      cache.draw(canvas, cacheKey, paintStatic);
    } else {
      paintStatic(canvas);
    }

    // Synchronized cursor-tracked specular refraction along the active tab's
    // open-bottom contour (left, top, right + flares — zero bottom line).
    final opacity = resolveOpacity?.call() ?? 0.0;
    final cursor = opacity > 0.001 ? resolveCursor?.call() : null;
    if (cursor != null && specularPeak != null && specularMid != null) {
      const specR = 190.0;
      if (cursor.dx >= -specR &&
          cursor.dx <= w + specR &&
          cursor.dy >= -specR &&
          cursor.dy <= h + specR) {
        if (clippedStroke) {
          canvas
            ..save()
            ..clipRect(
              Rect.fromLTRB(seamClipL, -4.0, seamClipR, seamY + 4.0),
              doAntiAlias: false,
            );
        }
        _shaderStrokeP
          ..strokeWidth = outlineSw
          ..strokeJoin = join;
        final clearMid = specularMid!.withValues(alpha: 0.0);
        final specShader = ui.Gradient.radial(
          cursor,
          specR,
          [
            specularPeak!.withValues(alpha: 0.34 * opacity),
            specularMid!.withValues(alpha: 0.19 * opacity),
            clearMid,
            clearMid,
          ],
          const [0.0, 0.38, 0.74, 1.0],
        );
        _shaderStrokeP.shader = specShader;
        try {
          canvas.drawPath(outline, _shaderStrokeP);
        } finally {
          _shaderStrokeP.shader = null;
          specShader.dispose();
        }
        if (clippedStroke) {
          canvas.restore();
        }
        onSpecularPainted?.call();
      }
    }
  }

  @override
  bool shouldRepaint(IslandTabShape old) =>
      old.fill != fill ||
      old.seamCover != seamCover ||
      old.line != line ||
      old.lineBottom != lineBottom ||
      old.rimStroke != rimStroke ||
      old.overhang != overhang ||
      old.flareLeft != flareLeft ||
      old.topGlowCore != topGlowCore ||
      old.topGlowFlank != topGlowFlank ||
      old.topAuraColor != topAuraColor ||
      old.specularPeak != specularPeak ||
      old.specularMid != specularMid ||
      !identical(old.staticCache, staticCache);
}

/// A segment of a segmented control on a card (a panel's views): the one
/// [selected] filled, the others the hover's alone (see
/// [Islands.segmentFill]).
class IslandSegment extends StatefulWidget {
  const IslandSegment({
    super.key,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  /// Its height, in a row taller than it.
  static const height = 24.0;

  @override
  State<IslandSegment> createState() => _IslandSegmentState();
}

class _IslandSegmentState extends State<IslandSegment> {
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    if (widget.selected) _reveal();
  }

  @override
  void didUpdateWidget(IslandSegment oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _reveal();
  }

  /// Picked in a row that scrolls (a narrow panel's): scrolled to, whole.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || Scrollable.maybeOf(context) == null) return;
    unawaited(Scrollable.ensureVisible(context));
  });

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: Center(
        child: OpticalControlSurface.tab(
          borderRadius: BorderRadius.circular(Islands.controlRadius),
          selected: widget.selected,
          hovered: _hovered,
          backgroundDuration: const Duration(milliseconds: 140),
          height: IslandSegment.height,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          fallbackDecoration: BoxDecoration(
            color: Islands.segmentFill(
              selected: widget.selected,
              hovered: _hovered,
            ),
            borderRadius: BorderRadius.circular(Islands.controlRadius),
          ),
          child: widget.child,
        ),
      ),
    ),
  );
}

/// Between two tabs over a card, [width] wide: a short line where neither
/// is in front ([shown]), as a browser's between its tabs behind; at the
/// foot of the row, level with the tabs.
class IslandTabSeparator extends StatelessWidget {
  const IslandTabSeparator({super.key, required this.shown, this.width = 2});

  final bool shown;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: shown
        ? LayoutBuilder(
            builder: (context, constraints) => Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                height: IslandTab.heightIn(constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Center(
                    child: Container(width: 1, color: Islands.line),
                  ),
                ),
              ),
            ),
          )
        : null,
  );
}

/// What is under it is on a card of [color] (see [HeadedIsland]): its
/// lists on the card's color rather than the side bar's, its tabs as a
/// browser's ([IslandTab]'s look), its strip on the window's color; its
/// last [footer] on the window's color too, under the card. Not islands
/// ([card] false): a part of [color], what is on it as before the islands,
/// the row under it all the same.
class IslandSurface extends InheritedWidget {
  const IslandSurface({
    super.key,
    required this.color,
    this.footer = 0,
    this.card = true,
    required super.child,
  });

  final Color color;
  final double footer;
  final bool card;

  static IslandSurface? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IslandSurface>();

  /// The card's color, where there is one.
  static Color? colorOf(BuildContext context) => switch (_of(context)) {
    final surface? when surface.card => surface.color,
    _ => null,
  };

  /// Whether it is on a part that has its own color, a card or not: none
  /// of its own needed.
  static bool on(BuildContext context) => _of(context) != null;

  /// How high the row under the card is, where there is one (see
  /// [Islands.belowHeight]); else 0.
  static double footerOf(BuildContext context) => _of(context)?.footer ?? 0;

  @override
  bool updateShouldNotify(IslandSurface old) =>
      old.color != color || old.footer != footer || old.card != card;
}

/// [child] on a card of [color], all but its first [header] and its last
/// [footer] high on the window's color: a part's title or tabs over its
/// card, the tab in front one with the card (an [IslandSurface] under it);
/// a conversation's branch under it. The card's outline along the header's
/// last row, which the tab in front covers. Not islands ([IslandStyle]):
/// all but its [footer] a part of [color], [border] about that.
class HeadedIsland extends StatefulWidget {
  const HeadedIsland({
    super.key,
    required this.header,
    this.footer = 0,
    required this.color,
    this.border,
    this.footerLine,
    this.footerColor,
    required this.child,
  });

  final double header;
  final double footer;
  final Color color;

  /// Not islands: the lines about the part (a side bar's beside it), and
  /// over the footer (the status bar's, which it is in line with).
  final Border? border;
  final Color? footerLine;

  /// Not islands: under the footer (the status bar's color), else the
  /// window's shows.
  final Color? footerColor;
  final Widget child;

  @override
  State<HeadedIsland> createState() => _HeadedIslandState();
}

class _HeadedIslandState extends State<HeadedIsland> {
  /// Its top left corner square & tab-card link (see [IslandCorner]).
  final _link = IslandCardLink();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!Islands.on(context)) return _flat();
    return _card();
  }

  /// As before the islands: the part flush, its [HeadedIsland.border]
  /// about it; the footer on the window's color under it.
  Widget _flat() {
    final border = widget.border;
    final footer = widget.footer;
    return IslandSurface(
      color: widget.color,
      footer: footer,
      card: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            bottom: footer,
            child: ColoredBox(color: widget.color),
          ),
          // Always there: what is in it keeps its place in the stack as
          // the footer comes and goes.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: footer,
            child: ColoredBox(color: widget.footerColor ?? Colors.transparent),
          ),
          widget.child,
          // Over what is in it (its tabs' strip has a color of its own).
          if (border != null)
            Positioned.fill(
              bottom: footer,
              child: IgnorePointer(
                child: DecoratedBox(decoration: BoxDecoration(border: border)),
              ),
            ),
          if (widget.footerLine case final line? when footer > 0)
            Positioned(
              left: 0,
              right: 0,
              bottom: footer - 1,
              height: 1,
              child: IgnorePointer(child: ColoredBox(color: line)),
            ),
        ],
      ),
    );
  }

  Widget _card() => IslandCorner(
    square: _link.square,
    link: _link,
    child: IslandSurface(
      color: widget.color,
      footer: widget.footer,
      child: IslandCornerRadius(
        square: _link.square,
        builder: (context, topLeft, child) {
          final hasBands = widget.header > 0 || widget.footer > 0;
          const inner = Radius.circular(Islands.radius - 1);
          final clipped = hasBands
              ? ClipPath(
                  clipper: _HeadedClip(widget.header, widget.footer, topLeft),
                  child: child,
                )
              : OpticalRRectClip(
                  inset: const EdgeInsets.all(1),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(math.max(0.0, topLeft - 1)),
                    topRight: inner,
                    bottomLeft: inner,
                    bottomRight: inner,
                  ),
                  child: child!,
                );
          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                top: math.max(0.0, widget.header - 1),
                bottom: widget.footer,
                child: Island(
                  color: widget.color,
                  topLeft: topLeft,
                  cardLink: _link,
                  clipChild: false,
                  child: const SizedBox.expand(),
                ),
              ),
              // Inside the outline, with its corners; the header and the
              // footer as they are.
              clipped,
            ],
          );
        },
        child: widget.child,
      ),
    ),
  );
}

class _HeadedClip extends CustomClipper<Path> {
  _HeadedClip(this.header, this.footer, this.topLeft);

  final double header;
  final double footer;

  /// The card's top left corner's radius (see [Island.topLeft]).
  final double topLeft;

  @override
  Path getClip(Size size) {
    final top = math.max(0.0, header - 1);
    final bottom = size.height - footer;
    const inner = Radius.circular(Islands.radius - 1);
    return Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, header))
      ..addRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(1, top + 1, size.width - 1, bottom - 1),
          topLeft: Radius.circular(math.max(0.0, topLeft - 1)),
          topRight: inner,
          bottomLeft: inner,
          bottomRight: inner,
        ),
      )
      ..addRect(Rect.fromLTRB(0, bottom, size.width, size.height));
  }

  @override
  bool shouldReclip(_HeadedClip old) =>
      old.header != header || old.footer != footer || old.topLeft != topLeft;
}

/// Whether the row under a conversation's card (its branch, see
/// [Islands.belowHeight]) is shown by what is around it rather than under
/// the card: under the terminals' card below the conversation's, at the
/// window's foot.
class IslandFootHosted extends InheritedWidget {
  const IslandFootHosted({
    super.key,
    required this.hosted,
    required super.child,
  });

  final bool hosted;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IslandFootHosted>()?.hosted ??
      false;

  @override
  bool updateShouldNotify(IslandFootHosted old) => old.hosted != hosted;
}

/// What is under it is the first tab of a strip flush with its card's left
/// edge (see [IslandTab.atStart]), for the tabs that do not take that
/// themselves (the IDE's).
class IslandTabStart extends InheritedWidget {
  const IslandTabStart({super.key, this.atStart = true, required super.child});

  final bool atStart;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IslandTabStart>()?.atStart ??
      false;

  @override
  bool updateShouldNotify(IslandTabStart old) => old.atStart != atStart;
}

/// A card's [child], [trailing] at the right of the row under it (the
/// IDE's status bar's right items under its chat, against the window's
/// edge), after what the card has there (see [leading]).
class IslandFootTrailing extends StatefulWidget {
  const IslandFootTrailing({
    super.key,
    required this.trailing,
    this.onRoom,
    required this.child,
  });

  final Widget? trailing;
  final Widget child;

  /// Told how wide [trailing] may be, as that changes: the row's width but
  /// what the card has there and [spacing].
  final ValueChanged<double>? onRoom;

  /// Between what the card has in the row and [trailing].
  static const spacing = 12.0;

  /// [child], what the card has in the row under it from [Islands.inset]:
  /// measured, for the room after it.
  /// Whether the row [context] is in has what is after it (the IDE's
  /// status bar's right items): what leads it keeps to its own width.
  static bool hosts(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FootLeading>() != null;

  static Widget leading(BuildContext context, Widget child) {
    final foot = context
        .dependOnInheritedWidgetOfExactType<_FootLeading>()
        ?.onWidth;
    return foot == null ? child : WidthReport(onWidth: foot, child: child);
  }

  @override
  State<IslandFootTrailing> createState() => _IslandFootTrailingState();
}

class _IslandFootTrailingState extends State<IslandFootTrailing> {
  double _width = 0;
  double _leading = 0;
  double? _room;
  bool _telling = false;

  void _onWidth(double width) => _measured(width: width);
  void _onLeading(double width) => _measured(leading: width);

  void _measured({double? width, double? leading}) {
    _width = width ?? _width;
    _leading = leading ?? _leading;
    if (_telling) return;
    _telling = true;
    // Told in layout: the room is told after the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _telling = false;
      if (!mounted) return;
      final room = math.max(
        0.0,
        _width - Islands.inset - _leading - IslandFootTrailing.spacing,
      );
      if (room == _room) return;
      widget.onRoom?.call(_room = room);
    });
  }

  @override
  Widget build(BuildContext context) {
    final trailing = widget.trailing;
    return _FootLeading(
      onWidth: _onLeading,
      child: WidthReport(
        onWidth: _onWidth,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (trailing != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: Islands.belowHeight,
                // What does not fit, a moment as the row narrows, scrolls,
                // its end shown.
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: trailing,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FootLeading extends InheritedWidget {
  const _FootLeading({required this.onWidth, required super.child});

  final ValueChanged<double> onWidth;

  @override
  bool updateShouldNotify(_FootLeading oldWidget) =>
      oldWidget.onWidth != onWidth;
}

/// [child], telling [onWidth] its width as it is laid out: as it changes,
/// and again as [onWidth] does.
class WidthReport extends SingleChildRenderObjectWidget {
  const WidthReport({super.key, required this.onWidth, super.child});

  final ValueChanged<double> onWidth;

  @override
  RenderWidthReport createRenderObject(BuildContext context) =>
      RenderWidthReport(onWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderWidthReport renderObject,
  ) => renderObject.onWidth = onWidth;
}

class RenderWidthReport extends RenderProxyBox {
  RenderWidthReport(this._onWidth);

  ValueChanged<double> _onWidth;
  set onWidth(ValueChanged<double> value) {
    if (value == _onWidth) return;
    _onWidth = value;
    _last = null;
    markNeedsLayout();
  }

  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size.width != _last) _onWidth(_last = size.width);
  }
}
