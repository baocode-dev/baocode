import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/floating/floating_registry.dart';
import '../chat/widgets/hover_builder.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../theme/codicons.dart';
import '../theme/theme_optical_widgets.dart';
import '../theme/thickness_border.dart';
import '../theme/workbench_theme.dart' show themeColors;
import '../workspace/window_controls.dart';
import 'ide_quick_input.dart' show IdeQuickInput;

/// Unified modal dialog launcher: matches [SearchPalette]'s crisp, restrained
/// surface ([IdeQuickInput.backgroundOf] + [IdeQuickInput.border]) with a
/// subtle animated scale + slide + fade entrance and exit.
Future<T?> showIdeModal<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color barrierColor = IdeModal.defaultBarrierColor,
  Alignment alignment = Alignment.center,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
}) {
  final reduced = MediaQuery.disableAnimationsOf(context);
  final themes = InheritedTheme.capture(
    from: context,
    to: Navigator.of(context, rootNavigator: useRootNavigator).context,
  );
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _IdeModalRoute<T>(
      builder: builder,
      themes: themes,
      barrierDismissible: barrierDismissible,
      barrierLabel: context.l10n.commonDismiss,
      barrierColor: barrierColor,
      alignment: alignment,
      reducedMotion: reduced,
      settings: routeSettings,
    ),
  );
}

class _IdeModalRoute<T> extends PopupRoute<T> {
  _IdeModalRoute({
    required this.builder,
    required this.themes,
    required this.barrierDismissible,
    required this.barrierLabel,
    required this.barrierColor,
    required this.alignment,
    required this.reducedMotion,
    super.settings,
  });

  final WidgetBuilder builder;
  final CapturedThemes themes;
  final Alignment alignment;
  final bool reducedMotion;
  CurvedAnimation? _curved;
  CurvedAnimation? _barrierCurved;

  @override
  final bool barrierDismissible;

  @override
  final String barrierLabel;

  @override
  final Color barrierColor;

  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : IdeModal.enterDuration;

  @override
  Duration get reverseTransitionDuration =>
      reducedMotion ? Duration.zero : IdeModal.exitDuration;

  @override
  void dispose() {
    _curved?.dispose();
    _barrierCurved?.dispose();
    super.dispose();
  }

  @override
  Widget buildModalBarrier() {
    // While dismissing, stop blocking semantics of the route underneath so
    // background rebuilds triggered on confirm (e.g. creating a workspace)
    // flush cleanly while the scrim fades out.
    if (animation != null && !animation!.isForwardOrCompleted) {
      if (barrierColor.a == 0 || offstage) return const SizedBox.shrink();
      _barrierCurved ??= CurvedAnimation(
        parent: animation!,
        curve: barrierCurve,
      );
      return FadeTransition(
        opacity: _barrierCurved!,
        child: ColoredBox(color: barrierColor),
      );
    }
    final barrier = super.buildModalBarrier();
    if (!WindowControls.handlesTitleDoubleClick &&
        !WindowControls.movesByHeader) {
      return barrier;
    }
    final barHeight = WindowControls.headerInset > 0
        ? WindowControls.headerInset
        : AppMetrics.titleBarHeight;
    return Stack(
      fit: StackFit.expand,
      children: [
        barrier,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: barHeight,
          child: _ModalTitleBarDragArea(
            dismissible: barrierDismissible,
            onDismiss: () => navigator?.maybePop(),
          ),
        ),
      ],
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(builder(context));

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reducedMotion) return child;
    _curved ??= CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return IdeModal.transitionCurved(_curved!, child, alignment: alignment);
  }
}

/// Shared modal shell providing BaoCode's unified V5 surface, border, shadow,
/// responsive sizing, single-line base-size header, dividerless footer, and
/// `Esc` dismissal.
class IdeModal extends StatelessWidget {
  const IdeModal({
    super.key,
    required this.child,
    this.width,
    this.height,
    this.maxWidth = 480,
    this.maxHeight,
    this.alignment = const Alignment(0, -0.15),
    this.margin,
    this.island = false,
    this.title,
    this.titleSuffix,
    this.subtitle,
    this.headerLeading,
    this.headerTrailing,
    this.showCloseButton = true,
    this.closeEnabled = true,
    this.footer,
    this.footerLeading,
    this.actions,
    this.bodyPadding,
    this.onClose,
    this.handleEscape = true,
    this.autofocusScope = true,
  });

  /// Light translucent modal backdrop matching [SearchPalette].
  static const defaultBarrierColor = Color(0x33000000);
  static const enterDuration = Duration(milliseconds: 160);
  static const exitDuration = Duration(milliseconds: 110);
  static const cornerRadius = 12.0;
  static const buttonRadius = 6.0;
  static const islandCardRadius = 9.0;
  static const buttonPadding = EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 5,
  );

  /// Smooth enter/exit transition: fade + subtle `0.97 → 1.0` scale +
  /// fractional slide settle, driven purely by [RenderObject] transitions so
  /// child widgets never rebuild per frame.
  static Widget transition(
    Animation<double> animation,
    Widget child, {
    Alignment alignment = Alignment.center,
  }) => transitionCurved(
    CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    ),
    child,
    alignment: alignment,
  );

  /// Same as [transition], using a caller-owned curved [animation] so routes
  /// can cache and dispose it across builds.
  static Widget transitionCurved(
    Animation<double> animation,
    Widget child, {
    Alignment alignment = Alignment.center,
  }) => FadeTransition(
    opacity: Tween<double>(begin: 0.004, end: 1.0).animate(animation),
    child: SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0, -0.012),
        end: Offset.zero,
      ).animate(animation),
      child: ScaleTransition(
        alignment: alignment,
        scale: Tween<double>(begin: 0.97, end: 1.0).animate(animation),
        child: child,
      ),
    ),
  );

  /// Surface fill matching [SearchPalette] / [IdeQuickInput].
  static Color surfaceOf(BuildContext context) =>
      IdeQuickInput.backgroundOf(context);

  /// Crisp hairline modal outline visible on every theme.
  static Color get borderColor => IdeQuickInput.border;

  /// Standard subtle section divider inside a modal.
  static Color get dividerColor {
    final fg = themeColors['editor.foreground'];
    return fg.withValues(alpha: fg.a * 0.08);
  }

  /// Radius for [IdeButton]s rendered inside an [IdeModal] footer.
  static double? footerButtonRadiusOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_IdeModalFooterScope>() != null
      ? buttonRadius
      : null;

  /// Padding for [IdeButton]s rendered inside an [IdeModal] footer.
  static EdgeInsets? footerButtonPaddingOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_IdeModalFooterScope>() != null
      ? buttonPadding
      : null;

  /// Main body content of the modal.
  final Widget child;

  /// Explicit target width (clamped to viewport minus 32px); falls back to
  /// [maxWidth].
  final double? width;
  final double? height;
  final double maxWidth;
  final double? maxHeight;
  final Alignment alignment;
  final EdgeInsetsGeometry? margin;

  /// When true, uses [AppColors.background] as the modal canvas so multi-pane
  /// dialogs can host inner [IdeModalIslandCard] content panes without divider
  /// lines.
  final bool island;

  /// Optional single-line base-size (`13px`) header title, with an optional
  /// inline muted [titleSuffix] (or legacy [subtitle], also rendered inline).
  final String? title;
  final String? titleSuffix;
  final String? subtitle;
  final Widget? headerLeading;
  final Widget? headerTrailing;
  final bool showCloseButton;
  final bool closeEnabled;

  /// Optional custom footer widget, or structured [footerLeading] + [actions].
  final Widget? footer;
  final Widget? footerLeading;
  final List<Widget>? actions;

  /// Padding around [child]; defaults to `16, 6, 16, 8/16` when [title] is set,
  /// or [EdgeInsets.zero] when rendering raw custom layout inside the shell.
  final EdgeInsetsGeometry? bodyPadding;

  /// Called on `×` click or `Esc`; defaults to `Navigator.maybePop(context)`.
  final VoidCallback? onClose;
  final bool handleEscape;
  final bool autofocusScope;

  void _close(BuildContext context) {
    if (!closeEnabled) return;
    if (onClose case final close?) {
      close();
    } else {
      Navigator.maybePop(context);
    }
  }

  static bool _isImeComposing() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    final state =
        focusContext is StatefulElement &&
            focusContext.state is EditableTextState
        ? focusContext.state as EditableTextState
        : focusContext.findAncestorStateOfType<EditableTextState>();
    if (state == null) return false;
    final composing = state.textEditingValue.composing;
    return composing.isValid && !composing.isCollapsed;
  }

  void _handleEscape(BuildContext context) {
    if (_isImeComposing()) return;
    const esc = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.escape,
      logicalKey: LogicalKeyboardKey.escape,
      timeStamp: Duration.zero,
    );
    if (FloatingRegistry.isPopoverOpen) {
      final result = FloatingRegistry.handleKey(esc);
      if (result == KeyEventResult.handled ||
          FloatingRegistry.dismissPopover()) {
        return;
      }
    } else if (FloatingRegistry.isTooltipOpen) {
      if (FloatingRegistry.handleKey(esc) == KeyEventResult.handled) {
        return;
      }
    }
    _close(context);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final resolvedWidth = math.min(
      width ?? maxWidth,
      math.max(260.0, size.width - 32),
    );
    final viewportMaxHeight = math.max(
      200.0,
      size.height - math.max(48.0, WindowControls.headerInset + 32),
    );
    final resolvedMaxHeight = maxHeight == null
        ? viewportMaxHeight
        : math.min(maxHeight!, viewportMaxHeight);
    final resolvedHeight = height == null
        ? null
        : math.min(height!, resolvedMaxHeight);

    final hasStructuredHeader = title != null;
    final hasStructuredFooter =
        footer != null ||
        footerLeading != null ||
        (actions != null && actions!.isNotEmpty);

    Widget body = child;
    final padding =
        bodyPadding ??
        (hasStructuredHeader
            ? EdgeInsets.fromLTRB(16, 6, 16, hasStructuredFooter ? 8 : 16)
            : EdgeInsets.zero);
    if (padding != EdgeInsets.zero) {
      body = Padding(padding: padding, child: body);
    }

    Widget surface = IdeModalSurface(
      borderRadius: cornerRadius,
      backgroundColor: island ? AppColors.background : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: resolvedWidth,
          maxWidth: resolvedWidth,
          minHeight: resolvedHeight ?? 0,
          maxHeight: resolvedHeight ?? resolvedMaxHeight,
        ),
        child: hasStructuredHeader || hasStructuredFooter
            ? Column(
                mainAxisSize: resolvedHeight == null
                    ? MainAxisSize.min
                    : MainAxisSize.max,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasStructuredHeader) _buildHeader(context),
                  if (resolvedHeight != null)
                    Expanded(child: body)
                  else
                    Flexible(child: body),
                  if (hasStructuredFooter) _buildFooter(context),
                ],
              )
            : body,
      ),
    );

    if (margin case final m?) {
      surface = Padding(padding: m, child: surface);
    }

    Widget positioned = Align(alignment: alignment, child: surface);
    if (autofocusScope) {
      positioned = FocusScope(autofocus: true, child: positioned);
    }
    if (handleEscape) {
      positioned = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              _handleEscape(context),
        },
        child: positioned,
      );
    }
    return positioned;
  }

  Widget _buildHeader(BuildContext context) {
    final inlineSuffix = titleSuffix ?? subtitle;
    final hasSuffix = inlineSuffix != null && inlineSuffix.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (headerLeading case final leading?) ...[
            leading,
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Row(
              children: [
                Flexible(
                  flex: hasSuffix ? 0 : 1,
                  child: Text(
                    title!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
                if (hasSuffix) ...[
                  Text(
                    ' · ',
                    style: TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      inlineSuffix,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (headerTrailing case final trailing?) ...[
            const SizedBox(width: 8),
            trailing,
          ],
          if (showCloseButton) ...[
            const SizedBox(width: 4),
            IdeModalCloseButton(
              onTap: closeEnabled ? () => _close(context) : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final customFooter = footer;
    return _IdeModalFooterScope(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
        child:
            customFooter ??
            Row(
              children: [
                if (footerLeading case final leading?) ...[
                  leading,
                  const SizedBox(width: 12),
                ],
                if (actions case final actionList?)
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: actionList,
                      ),
                    ),
                  ),
              ],
            ),
      ),
    );
  }
}

class _IdeModalFooterScope extends InheritedWidget {
  const _IdeModalFooterScope({required super.child});

  @override
  bool updateShouldNotify(_IdeModalFooterScope oldWidget) => false;
}

/// Shared floating surface shell for modals and command palettes: lifted fill,
/// 4-stop vertical [ThicknessBorderDecoration] foreground edge, and soft
/// dual-layer elevation shadow.
class IdeModalSurface extends StatelessWidget {
  const IdeModalSurface({
    super.key,
    required this.child,
    this.borderRadius = IdeModal.cornerRadius,
    this.backgroundColor,
  });

  final Widget child;
  final double borderRadius;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    return OpticalDialogSurface.wrap(
      borderRadius: radius,
      withMaterial: true,
      enableHoverRim: true,
      child: child,
      fallback: (body) => _solidSurface(context, radius, body),
    );
  }

  Widget _solidSurface(BuildContext context, BorderRadius radius, Widget body) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = backgroundColor ?? IdeModal.surfaceOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.48 : 0.14),
            blurRadius: isDark ? 28 : 22,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ThicknessBorderDecoration.fromSurface(
          color: fill,
          borderRadius: borderRadius,
          isDark: isDark,
          paintFill: false,
        ),
        child: Material(
          color: fill,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: body,
        ),
      ),
    );
  }
}

/// Pure content card hosted inside an [IdeModal] with `island: true` so
/// multi-pane dialogs get crisp spatial separation without divider lines.
class IdeModalIslandCard extends StatelessWidget {
  const IdeModalIslandCard({
    super.key,
    required this.child,
    this.borderRadius = IdeModal.islandCardRadius,
  });

  final Widget child;
  final double borderRadius;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: AppColors.code,
      borderRadius: BorderRadius.circular(borderRadius),
      border: Border.all(color: AppColors.partBorder),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

/// Compact `24×24` close button matching [SearchPalette] / toolbar buttons.
class IdeModalCloseButton extends StatelessWidget {
  const IdeModalCloseButton({super.key, required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    label: context.l10n.commonClose,
    child: HoverBuilder(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered && onTap != null
                  ? themeColors['toolbar.hoverBackground']
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Icon(
              Codicons.close,
              size: 14,
              color: hovered && onTap != null
                  ? AppColors.text
                  : AppColors.textMuted,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Top-edge strip on a modal route's barrier so dragging the window's title
/// bar still moves the window while a modal is open (macOS / Linux).
/// A plain click without dragging still dismisses a [dismissible] modal; a
/// double click on a non-dismissible modal triggers the system title-bar
/// action.
class _ModalTitleBarDragArea extends StatefulWidget {
  const _ModalTitleBarDragArea({
    required this.dismissible,
    required this.onDismiss,
  });

  final bool dismissible;
  final VoidCallback onDismiss;

  @override
  State<_ModalTitleBarDragArea> createState() => _ModalTitleBarDragAreaState();
}

class _ModalTitleBarDragAreaState extends State<_ModalTitleBarDragArea> {
  int? _pointer;
  Offset _pressedAt = Offset.zero;
  Offset? _firstClick;
  Timer? _firstClickTimer;

  void _resetClick() {
    _firstClickTimer?.cancel();
    _firstClickTimer = null;
    _firstClick = null;
  }

  void _reset() {
    _resetClick();
    _pointer = null;
  }

  @override
  void dispose() {
    _firstClickTimer?.cancel();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) {
      _reset();
      return;
    }
    if (_firstClick case final first?
        when (event.position - first).distance > kDoubleTapSlop) {
      _resetClick();
    }
    _firstClickTimer?.cancel();
    _pointer = event.pointer;
    _pressedAt = event.position;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    if (event.buttons != kPrimaryButton) {
      _reset();
      return;
    }
    if ((event.position - _pressedAt).distance > kDoubleTapTouchSlop) {
      _reset();
      unawaited(
        WindowControls.dragWindow(
          viewId: View.of(context).viewId,
          at: event.timeStamp,
        ),
      );
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    if (widget.dismissible) {
      _resetClick();
      widget.onDismiss();
      return;
    }
    if (_firstClick == null) {
      _firstClick = _pressedAt;
      _firstClickTimer = Timer(kDoubleTapTimeout, _resetClick);
    } else {
      _resetClick();
      unawaited(WindowControls.handleTitleDoubleClick());
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    _reset();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: _onPointerDown,
    onPointerMove: _onPointerMove,
    onPointerUp: _onPointerUp,
    onPointerCancel: _onPointerCancel,
    child: const SizedBox.expand(),
  );
}
