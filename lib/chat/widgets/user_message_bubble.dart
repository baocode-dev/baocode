import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:bao_markdown/bao_markdown.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:flutter_svg/flutter_svg.dart';

import '../../ide/ide_hover.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_optical_widgets.dart';
import '../../theme/theme_surface_style.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../chat_find.dart';
import '../chat_models.dart';
import '../composer/composer_embeds.dart';
import '../composer/composer_files.dart'
    show codeAppendix, hasMoreNewlinesThan, splitCodeAppendix;
import '../composer/message_recall_drag.dart';
import '../side_panel/file_link_menu.dart';
import '../user_message_style.dart';
import 'assistant_text.dart';
import 'code_citation.dart';
import 'fade_curve.dart';
import 'image_thumbnails.dart';
import 'inline_code.dart';
import 'own_selection.dart';
import 'selectable_token.dart';

/// A sent user message, echoed as text: `@paths`, `[path:lines]` and a
/// leading `/command` in it show as the same inline tags as in the composer.
/// The lines a message carries after its text (see [codeAppendix]) show in
/// their tags only.
/// Clicking it opens it when [onEdit] is set: for editing, or where it
/// cannot be edited (e.g. what a subagent was asked), read only (see
/// [UserMessageViewer]). Dragging still selects text.
///
/// A long message shows its first lines, fading out at the bottom over an
/// expand icon; the click that opens it shows it all (scrolling past the
/// editor's maximum height).
///
/// The click is read from raw pointer events rather than a tap recognizer:
/// a recognizer would compete with the history's text selection for the
/// same press, and win Shift+clicks meant to extend the selection.
class UserMessageBubble extends StatefulWidget {
  const UserMessageBubble({
    super.key,
    required this.text,
    this.images = const [],
    this.onEdit,
    this.onRewind,
    this.recallDragData,
  });

  final String text;
  final List<ImageAttachment> images;
  final VoidCallback? onEdit;

  /// Goes back to before this message without sending it; no button when
  /// null (the conversation cannot rewind).
  final VoidCallback? onRewind;

  /// When set, the bubble (after a brief hold) and its rewind button can be
  /// dragged directly into the composer to recall and edit the message.
  final MessageRecallDragData? recallDragData;

  /// Its corners; what answers it is inset this much at either side.
  static const radius = 8.0;

  /// Rounded bubble decoration matching [UserMessageBubble]'s exact surface,
  /// rim, and optical depth gradient, without the chat tail.
  static Decoration plainDecoration({double radius = _MessageShape.radius}) {
    final style = ThemeSurfaceStyle.current;
    if (style != null) {
      return _OpticalBubbleDecoration(style, fitted: false, radius: radius);
    }
    return BoxDecoration(
      color: AppColors.bubbleFill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: AppColors.bubbleBorder()),
    );
  }

  /// Lines a long message shows of itself until opened.
  static const collapsedLines = _collapsedLines;

  /// The bubble in [item] (an item of the history, laid out): where it is
  /// on screen and its outline, for [UserMessageEditMorph] to open from.
  static UserMessageFrame? frameIn(RenderObject item) {
    _RenderWidthFactor? found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is _RenderWidthFactor) {
        found = node;
      } else {
        node.visitChildren(visit);
      }
    }

    visit(item);
    final box = found?.child;
    if (box == null || !box.attached || !box.hasSize) return null;
    final fitted = UserMessageStyle.current.value == UserMessageStyle.bubble;
    return (
      // On screen, zoomed (see UiZoom) as its place is.
      rect: MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      ),
      radius: fitted ? _MessageShape.radius : radius,
      tail: fitted ? 1.0 : 0.0,
    );
  }

  @override
  State<UserMessageBubble> createState() => _UserMessageBubbleState();
}

/// A message's bubble: where it is on screen, its corners' radius, and how
/// much of a tail it has (see [UserMessageStyle.bubble]).
typedef UserMessageFrame = ({Rect rect, double radius, double tail});

/// Lines shown of a collapsed message. Messages up to one line longer show
/// in full: hiding a single line is not worth it.
const _collapsedLines = 3;
const _lineHeight = 13.5 * 1.5;

TextStyle get _messageStyle => TextStyle(
  color: AppColors.textPrimary,
  fontSize: 13.5,
  height: 1.5,
  // Centers glyphs in the line box, which the inline tags center on.
  leadingDistribution: TextLeadingDistribution.even,
);

/// Lines / characters above which a collapsed bubble or preview bounds the
/// rendered body prefix so a 20,000-line raw message never stalls Skia/Impeller
/// shaping a single giant paragraph.
const _massiveBubbleLines = 200;
const _massiveBubbleChars = 16000;

/// First [maxLines] lines / [maxChars] characters of [body] (respecting UTF-16
/// surrogate pairs), leaving the rest out when building a collapsed preview.
String _boundedBodyPrefix(
  String body, {
  required int maxLines,
  required int maxChars,
}) {
  var end = math.min(body.length, maxChars);
  var lines = 0;
  var at = 0;
  while (at < end) {
    final nl = body.indexOf('\n', at);
    if (nl < 0 || nl >= end) break;
    if (++lines >= maxLines) {
      end = nl;
      break;
    }
    at = nl + 1;
  }
  if (end > 0 &&
      end < body.length &&
      (body.codeUnitAt(end - 1) & 0xFC00) == 0xD800) {
    end--;
  }
  return body.substring(0, end);
}

bool _isMassiveBody(String body) =>
    body.length > _massiveBubbleChars ||
    hasMoreNewlinesThan(body, _massiveBubbleLines);

/// [text], its tokens and references to its [images] as tags; after it,
/// tags for the images it does not refer to. The tags open the images:
/// there are no thumbnails.
TextSpan _messageSpan(
  String text,
  ComposerVocabulary vocabulary,
  List<ImageAttachment> images, {
  int? maxBodyLines,
  int? maxBodyChars,
}) {
  final byNumber = {for (final image in images) ?image.number: image};
  var effectiveText = text;
  if (maxBodyLines != null && maxBodyChars != null) {
    final (:body, :references) = splitCodeAppendix(text);
    if (body.length > maxBodyChars || hasMoreNewlinesThan(body, maxBodyLines)) {
      final prefix = _boundedBodyPrefix(
        body,
        maxLines: maxBodyLines,
        maxChars: maxBodyChars,
      );
      final kept = [
        for (final ref in references.values)
          if (prefix.contains(ref.reference)) ref,
      ];
      effectiveText = kept.isEmpty ? prefix : '$prefix${codeAppendix(kept)}';
    }
  }
  final pieces = composerPieces(
    composerContentFromText(
      effectiveText,
      vocabulary,
      images: byNumber.keys.toSet(),
    ),
  ).toList();
  final tagged = {
    for (final piece in pieces)
      if (piece case ComposerEmbed(type: ComposerImageEmbed.type, :final data))
        ComposerImageEmbed.decode(data),
  };
  // Numbered as they would be in the text; one sent before images were
  // numbered by its place among them.
  final untagged = [
    for (final (i, image) in images.indexed)
      if (!tagged.contains(image.number)) (image.number ?? i + 1, image),
  ];
  return TextSpan(
    style: _messageStyle,
    children: [
      for (final piece in pieces)
        switch (piece) {
          final String data => inlineCodeSpan(data, _messageStyle),
          ComposerEmbed(type: ComposerImageEmbed.type, :final data) =>
            ComposerImageChip.span(
              ComposerImageEmbed.decode(data),
              byNumber[ComposerImageEmbed.decode(data)],
              _messageStyle,
            ),
          ComposerEmbed(type: ComposerCodeEmbed.type, :final data) =>
            ComposerCodeChip.span(data, _messageStyle),
          ComposerEmbed(type: ComposerPastedTextEmbed.type, :final data) =>
            ComposerPastedTextChip.span(data, _messageStyle),
          ComposerEmbed(type: ComposerStashEmbed.type, :final data) =>
            ComposerStashChip.span(data, _messageStyle),
          ComposerEmbed(type: ComposerTokenEmbed.type, :final data) =>
            ComposerTokenChip.span(data, _messageStyle),
          _ => const TextSpan(),
        },
      for (final (i, (number, image)) in untagged.indexed) ...[
        if (i > 0 || text.isNotEmpty) const TextSpan(text: ' '),
        ComposerImageChip.span(number, image, _messageStyle),
      ],
    ],
  );
}

class _UserMessageBubbleState extends State<UserMessageBubble> {
  Offset? _pressedAt;
  bool _bubbleHover = false;
  bool _actionHover = false;
  bool _showRewind = false;
  bool _dragging = false;

  bool get _hovered => _bubbleHover || _actionHover;

  void _setBubbleHover(bool value) {
    if (_bubbleHover == value) return;
    setState(() {
      _bubbleHover = value;
      if (value && widget.onRewind != null) _showRewind = true;
    });
  }

  void _setActionHover(bool value) {
    if (_actionHover == value) return;
    setState(() {
      _actionHover = value;
      if (value && widget.onRewind != null) _showRewind = true;
    });
  }

  void _handleRewindHidden() {
    if (!mounted || _hovered || !_showRewind) return;
    setState(() => _showRewind = false);
  }

  @override
  void didUpdateWidget(UserMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onRewind == null && (_hovered || _showRewind)) {
      _bubbleHover = false;
      _actionHover = false;
      _showRewind = false;
    }
  }

  /// The press went to an image or a tag (which opens it whole instead).
  /// It hears the press first, being deeper (see [PreviewPressScope]).
  bool _pressOnImage = false;

  void _handleDown(PointerDownEvent event) {
    final primary =
        event.kind != PointerDeviceKind.mouse ||
        event.buttons == kPrimaryMouseButton;
    final onImage = _pressOnImage;
    _pressOnImage = false;
    _pressedAt =
        primary && !onImage && !HardwareKeyboard.instance.isShiftPressed
        ? event.position
        : null;
  }

  void _handleUp(PointerUpEvent event) {
    final pressedAt = _pressedAt;
    _pressedAt = null;
    if (pressedAt == null) return;
    // A click, not the end of a drag selection: a mouse's drag of a few
    // points selects (a character or two), and the editor or viewer that
    // a click opens would take the focus, and the copy, from it.
    final slop = event.kind == PointerDeviceKind.mouse ? 4.0 : kTouchSlop;
    if ((event.position - pressedAt).distance <= slop) {
      widget.onEdit?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: UserMessageStyle.current,
      builder: (context, style, _) => _build(context, style),
    );
  }

  Widget _build(BuildContext context, UserMessageStyle style) {
    final fitted = style == UserMessageStyle.bubble;
    final onRewind = widget.onRewind;
    final recallDragData = widget.recallDragData;
    final snapshot = MarkdownSnapshotScope.active(context);
    final showRewindAction =
        !snapshot && onRewind != null && _showRewind && !_dragging;
    final message = _buildBubble(
      context,
      fitted: fitted,
      reserveStickyRewind: !fitted && !snapshot && onRewind != null,
    );
    Widget draggableMessage = message;
    if (!snapshot && recallDragData != null) {
      draggableMessage = LongPressDraggable<MessageRecallDragData>(
        data: recallDragData,
        delay: const Duration(milliseconds: 200),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        hapticFeedbackOnStart: false,
        onDragStarted: () {
          _pressedAt = null;
          if (mounted) setState(() => _dragging = true);
        },
        onDragEnd: (_) {
          if (mounted) setState(() => _dragging = false);
        },
        onDraggableCanceled: (_, _) {
          if (mounted) setState(() => _dragging = false);
        },
        feedback: MessageRecallDragFeedback(data: recallDragData),
        childWhenDragging: Opacity(opacity: 0.32, child: message),
        child: message,
      );
    }
    if (onRewind == null) {
      return Align(
        alignment: Alignment.centerRight,
        child: _WidthFactor(
          maxWidthFactor: fitted ? _fittedWidth : 1,
          child: draggableMessage,
        ),
      );
    }
    final bubble = ChatMenuActionsRegion(
      actions: (c) => [
        IdeMenuAction(c.l10n.chatRewindToMessage, onSelected: onRewind),
      ],
      child: MouseRegion(
        onEnter: (_) => _setBubbleHover(true),
        onExit: (_) => _setBubbleHover(false),
        child: draggableMessage,
      ),
    );
    Widget rewindButton = _RewindCircleButton(
      visible: _hovered && !_dragging && !snapshot,
      tooltip: context.l10n.chatRewindToMessage,
      onTap: onRewind,
      onHidden: _handleRewindHidden,
    );
    if (recallDragData != null) {
      rewindButton = Draggable<MessageRecallDragData>(
        data: recallDragData,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        onDragStarted: () {
          _pressedAt = null;
          if (mounted) setState(() => _dragging = true);
        },
        onDragEnd: (_) {
          if (mounted) setState(() => _dragging = false);
        },
        onDraggableCanceled: (_, _) {
          if (mounted) setState(() => _dragging = false);
        },
        feedback: MessageRecallDragFeedback(data: recallDragData),
        childWhenDragging: const SizedBox(
          width: _RewindCircleButton.size,
          height: _RewindCircleButton.size,
        ),
        child: rewindButton,
      );
    }
    // Layer the floating rewind circle outside the bubble's pointer listener
    // so clicks never leak into onEdit or text selection, and keep the Stack's
    // size equal to the bubble so UserMessageBubble.frameIn stays exact.
    final layered = Stack(
      clipBehavior: Clip.none,
      children: [
        bubble,
        if (showRewindAction)
          Positioned(
            top: _rewindTop,
            // In bubble mode the circle sits flush with the bubble's tail edge
            // (_MessageShape.tailWidth = 7px) so it floats across the rounded
            // right rim while staying 100% inside the Stack hit-test box and
            // adding zero static right-side gutter. In sticky mode it aligns
            // with the reserved trailing lane inside the bubble padding so
            // long text is never occluded.
            right: fitted ? 0 : _stickyRewindInset,
            child: OwnSelection(
              child: MouseRegion(
                onEnter: (_) => _setActionHover(true),
                onExit: (_) => _setActionHover(false),
                child: rewindButton,
              ),
            ),
          ),
      ],
    );
    return Align(
      alignment: Alignment.centerRight,
      child: _WidthFactor(
        maxWidthFactor: fitted ? _fittedWidth : 1,
        child: layered,
      ),
    );
  }

  /// Vertical anchor that centers the 28px circle on a single-line bubble
  /// (height ≈ 41.25px) and pins it neatly to the first line of tall bubbles.
  static const _rewindTop = 6.5;

  /// Gap between the sticky bubble's trailing text edge and the rewind circle.
  static const _stickyRewindGap = 8.0;

  /// Distance from a sticky bubble's outer right edge to the rewind circle.
  static const _stickyRewindInset = 12.0;

  /// The most of the column a [UserMessageStyle.bubble] bubble takes.
  static const _fittedWidth = 0.85;

  Widget _buildBubble(
    BuildContext context, {
    required bool fitted,
    bool reserveStickyRewind = false,
  }) {
    final vocabulary = ComposerVocabulary.of(context);
    final style = ThemeSurfaceStyle.current;
    Widget body = Builder(
      builder: (context) {
        final holdsCurrent = ChatFindRow.holdsCurrent(context);
        final snapshot = MarkdownSnapshotScope.active(context);
        final massive =
            !holdsCurrent &&
            _isMassiveBody(splitCodeAppendix(widget.text).body);
        return _Collapsed(
          shrinkWrap: fitted,
          collapsedHeight: _lineHeight * _collapsedLines,
          // All of it while it holds the find's match at hand, or when
          // rendering a static image snapshot (unless massive).
          collapseAbove: holdsCurrent || (snapshot && !massive)
              ? double.infinity
              : _lineHeight * (_collapsedLines + 1),
          child: InlineCodeText(
            _messageSpan(
              widget.text,
              vocabulary,
              widget.images,
              maxBodyLines: massive ? 24 : null,
              maxBodyChars: massive ? 4000 : null,
            ),
            maxLines: massive ? _collapsedLines + 2 : null,
            overflow: massive ? TextOverflow.clip : null,
          ),
        );
      },
    );
    if (reserveStickyRewind) {
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: body),
          const SizedBox(width: _stickyRewindGap + _RewindCircleButton.size),
        ],
      );
    }
    return Listener(
      onPointerDown: _handleDown,
      onPointerUp: _handleUp,
      onPointerCancel: (_) => _pressedAt = null,
      child: PreviewPressScope(
        onPress: () => _pressOnImage = true,
        child: Container(
          // Constraints either way: a Container without them leaves out their
          // box, building its child anew as the style changes.
          constraints: fitted
              ? const BoxConstraints()
              : const BoxConstraints.tightFor(width: double.infinity),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          // As its editor and viewer: the chat input's.
          decoration: style != null
              ? _OpticalBubbleDecoration(style, fitted: fitted)
              : fitted
              ? ShapeDecoration(
                  color: AppColors.bubbleFill,
                  shape: _MessageShape(
                    side: BorderSide(color: AppColors.bubbleBorder()),
                  ),
                )
              : BoxDecoration(
                  color: AppColors.bubbleFill,
                  borderRadius: BorderRadius.circular(UserMessageBubble.radius),
                  border: Border.all(color: AppColors.bubbleBorder()),
                ),
          child: body,
        ),
      ),
    );
  }
}

/// Floating circular rewind button mounted only while hovered (or fading out).
class _RewindCircleButton extends StatefulWidget {
  const _RewindCircleButton({
    required this.visible,
    required this.tooltip,
    required this.onTap,
    required this.onHidden,
  });

  static const size = 28.0;
  static const _iconSize = 14.0;
  static const _iconAsset = 'assets/icons/lucide-undo-2.svg';

  final bool visible;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback onHidden;

  @override
  State<_RewindCircleButton> createState() => _RewindCircleButtonState();
}

class _RewindCircleButtonState extends State<_RewindCircleButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
    reverseDuration: const Duration(milliseconds: 110),
  )..addStatusListener(_handleStatus);
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<double> _scale = Tween<double>(
    begin: 0.86,
    end: 1.0,
  ).animate(_opacity);

  bool _hovered = false;
  bool _pressed = false;
  bool _disableAnimations = false;
  bool _hideScheduled = false;

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible) {
      _scheduleHidden();
    }
  }

  void _scheduleHidden() {
    if (_hideScheduled) return;
    _hideScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _hideScheduled = false;
      if (mounted && !widget.visible) widget.onHidden();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_disableAnimations) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      if (!widget.visible) _scheduleHidden();
    } else if (widget.visible) {
      if (_controller.status != AnimationStatus.forward &&
          _controller.status != AnimationStatus.completed) {
        _controller.forward();
      }
    } else if (_controller.value == 0.0) {
      _scheduleHidden();
    } else if (_controller.status != AnimationStatus.reverse) {
      _controller.reverse();
    }
  }

  @override
  void didUpdateWidget(_RewindCircleButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (_disableAnimations) {
      _controller.value = widget.visible ? 1.0 : 0.0;
      if (!widget.visible) _scheduleHidden();
      return;
    }
    if (widget.visible) {
      _controller.forward();
    } else if (_controller.value == 0.0) {
      _scheduleHidden();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  BoxDecoration _decoration(BuildContext context, ThemeSurfaceStyle? style) {
    final highContrast = themeColors.highContrast;
    if (highContrast) {
      final hoverBorder =
          themeColors.get('contrastActiveBorder') ?? AppColors.borderStrong;
      return BoxDecoration(
        color: AppColors.surfaceRaised,
        shape: BoxShape.circle,
        border: Border.all(
          color: _hovered ? hoverBorder : AppColors.borderStrong,
          width: _hovered ? 2.0 : 1.0,
        ),
      );
    }
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    if (style != null) {
      final baseTop = Color.lerp(
        style.popoverSurfaceTop,
        style.bubbleSurfaceTop,
        0.55,
      )!.withValues(alpha: 1.0);
      final baseBottom = Color.lerp(
        style.popoverSurfaceBottom,
        style.bubbleSurfaceBottom,
        0.45,
      )!.withValues(alpha: 1.0);
      final top = _hovered
          ? Color.lerp(baseTop, style.specularPeakColor, 0.08)!
          : baseTop;
      final bottom = _hovered
          ? Color.lerp(baseBottom, style.specularPeakColor, 0.06)!
          : baseBottom;
      return BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, bottom],
        ),
        border: Border.all(
          color: _hovered ? const Color(0x42D8DFFF) : const Color(0x28FFFFFF),
          width: style.rimStrokeWidthFor(dpr),
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0x66000000),
            blurRadius: _hovered ? 4 : 3,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: const Color(0x7500020A),
            blurRadius: _hovered ? 12 : 9,
            spreadRadius: -1,
            offset: const Offset(0, 3),
          ),
        ],
      );
    }
    final isDark =
        ThemeData.estimateBrightnessForColor(AppColors.bubbleFill) ==
        Brightness.dark;
    final baseFill =
        (isDark
                ? Color.lerp(
                    AppColors.bubbleFill,
                    AppColors.surfaceRaised,
                    0.35,
                  )!
                : AppColors.surfaceRaised)
            .withValues(alpha: 1.0);
    final fill = _hovered
        ? Color.alphaBlend(AppColors.bubbleHover, baseFill)
        : baseFill;
    final borderColor = Color.lerp(
      AppColors.bubbleBorder(),
      AppColors.textPrimary,
      isDark ? (_hovered ? 0.24 : 0.14) : (_hovered ? 0.16 : 0.08),
    )!;
    return BoxDecoration(
      shape: BoxShape.circle,
      color: fill,
      border: Border.all(color: borderColor),
      boxShadow: isDark
          ? const [
              BoxShadow(
                color: Color(0x52000000),
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
              BoxShadow(
                color: Color(0x5C000000),
                blurRadius: 10,
                spreadRadius: -1,
                offset: Offset(0, 3),
              ),
            ]
          : const [
              BoxShadow(
                color: Color(0x16000000),
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
              BoxShadow(
                color: Color(0x1C000000),
                blurRadius: 10,
                spreadRadius: -1,
                offset: Offset(0, 3),
              ),
            ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    final highContrast = themeColors.highContrast;
    final isDark =
        style != null ||
        ThemeData.estimateBrightnessForColor(AppColors.bubbleFill) ==
            Brightness.dark;
    final iconColor = highContrast || _hovered
        ? AppColors.textPrimary
        : AppColors.textPrimary.withValues(alpha: isDark ? 0.88 : 0.78);
    return IgnorePointer(
      ignoring: !widget.visible,
      child: FadeTransition(
        opacity: _opacity,
        child: ScaleTransition(
          scale: _scale,
          child: IdeHover(
            message: widget.tooltip,
            excludeFromSemantics: true,
            child: Semantics(
              button: true,
              label: widget.tooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() {
                  _hovered = false;
                  _pressed = false;
                }),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => setState(() => _pressed = true),
                  onTapUp: (_) => setState(() => _pressed = false),
                  onTapCancel: () => setState(() => _pressed = false),
                  onTap: widget.onTap,
                  child: AnimatedScale(
                    scale: _disableAnimations
                        ? 1.0
                        : (_pressed ? 0.92 : (_hovered ? 1.03 : 1.0)),
                    duration: _disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 90),
                    curve: Curves.easeOutCubic,
                    child: Container(
                      width: _RewindCircleButton.size,
                      height: _RewindCircleButton.size,
                      alignment: Alignment.center,
                      decoration: _decoration(context, style),
                      child: SvgPicture.asset(
                        _RewindCircleButton._iconAsset,
                        width: _RewindCircleButton._iconSize,
                        height: _RewindCircleButton._iconSize,
                        colorFilter: ColorFilter.mode(
                          iconColor,
                          BlendMode.srcIn,
                        ),
                      ),
                    ),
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

/// A sent message as its bubble shows it, cut to [maxLines] and nothing in
/// it to press: a glimpse of it elsewhere (the conversation's minimap). As
/// wide as its text at the right, or as the room, as
/// [UserMessageStyle.current] lays the bubbles out.
class UserMessagePreview extends StatelessWidget {
  const UserMessagePreview({
    super.key,
    required this.text,
    this.images = const [],
    this.maxLines = 4,
  });

  final String text;
  final List<ImageAttachment> images;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final fitted = UserMessageStyle.current.value == UserMessageStyle.bubble;
    final style = ThemeSurfaceStyle.current;
    final gradient = style == null
        ? null
        : LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [style.bubbleSurfaceTop, style.bubbleSurfaceBottom],
          );
    final border = style?.bubbleRimTop ?? AppColors.bubbleBorder();
    final bubble = Container(
      constraints: fitted
          ? const BoxConstraints()
          : const BoxConstraints.tightFor(width: double.infinity),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
      decoration: fitted
          ? ShapeDecoration(
              color: style == null ? AppColors.bubbleFill : null,
              gradient: gradient,
              shape: _MessageShape(side: BorderSide(color: border)),
            )
          : BoxDecoration(
              color: style == null ? AppColors.bubbleFill : null,
              gradient: gradient,
              borderRadius: BorderRadius.circular(UserMessageBubble.radius),
              border: Border.all(color: border),
            ),
      child: InlineCodeText(
        _messageSpan(
          text,
          ComposerVocabulary.of(context),
          images,
          maxBodyLines: maxLines * 6,
          maxBodyChars: 4000,
        ),
        maxLines: maxLines,
      ),
    );
    return Align(
      alignment: Alignment.centerRight,
      child: _WidthFactor(
        maxWidthFactor: fitted ? _UserMessageBubbleState._fittedWidth : 1,
        child: bubble,
      ),
    );
  }
}

/// A sent message opened where it cannot be edited: all of it, in place
/// of its bubble as the editor would be and looking like it, but read only.
/// Past the editor's maximum height it scrolls ([controller]); Esc closes
/// it ([onClose]).
class UserMessageViewer extends StatefulWidget {
  const UserMessageViewer({
    super.key,
    required this.text,
    this.images = const [],
    this.controller,
    required this.onClose,
  });

  final String text;
  final List<ImageAttachment> images;
  final ScrollController? controller;
  final VoidCallback onClose;

  /// As the editor's: ten lines, or a third of the window if less.
  static double maxHeight(BuildContext context) => math.max(
    _lineHeight * _collapsedLines,
    math.min(_lineHeight * 10, MediaQuery.sizeOf(context).height / 3),
  );

  @override
  State<UserMessageViewer> createState() => _UserMessageViewerState();
}

class _UserMessageViewerState extends State<UserMessageViewer> {
  /// Taken as it opens, as the editor's is: from the history, which had it
  /// for the click.
  final FocusNode _focus = FocusNode(debugLabel: 'Message viewer');
  final FocusNode _selectionFocus = FocusNode(
    debugLabel: 'Message viewer selection',
  );
  final GlobalKey _contentKey = GlobalKey();
  String? _selectedPlain;

  @override
  void initState() {
    super.initState();
    _selectionFocus.onKeyEvent = _handleSelectionKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _selectionFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleSelectionKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.keyC) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final primary = defaultTargetPlatform == TargetPlatform.macOS
        ? keys.isMetaPressed && !keys.isControlPressed && !keys.isAltPressed
        : keys.isControlPressed && !keys.isMetaPressed && !keys.isAltPressed;
    if (!primary || keys.isShiftPressed) return KeyEventResult.ignored;
    return _copyRichSelection()
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// Copies the current selection with rich composer atoms when any selected
  /// chip carries one; returns false to let [SelectionArea] do plain copy.
  bool _copyRichSelection() {
    final plain = _selectedPlain;
    final root = _contentKey.currentContext?.findRenderObject();
    if (plain == null || plain.isEmpty || root == null) return false;
    final selectedTokens = <RenderSelectableToken>[];
    void visit(RenderObject node) {
      if (node is RenderSelectableToken) {
        if (node.isSelected) selectedTokens.add(node);
        return;
      }
      node.visitChildren(visit);
    }

    visit(root);
    if (!selectedTokens.any((token) => token.richText != null)) return false;
    final rich = StringBuffer();
    var at = 0;
    var hasRich = false;
    for (final token in selectedTokens) {
      final index = plain.indexOf(token.text, at);
      if (index < 0) continue;
      rich.write(plain.substring(at, index));
      if (token.richText case final richFn?) {
        rich.write(richFn());
        hasRich = true;
      } else {
        rich.write(token.text);
      }
      at = index + token.text.length;
    }
    if (!hasRich) return false;
    rich.write(plain.substring(at));
    unawaited(
      MdClipboard.instance.write(
        MdClip(plain: plain, markdown: rich.toString(), fromPlain: true),
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final UserMessageViewer(:text, :images, :controller) = widget;
    final vocabulary = ComposerVocabulary.of(context);
    final style = ThemeSurfaceStyle.current;
    return Focus(
      focusNode: _focus,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: OpticalDialogSurface.wrap(
        borderRadius: BorderRadius.circular(10),
        topColor: style?.composerFrostedTop,
        bottomColor: style?.composerFrostedBottom,
        showTopHighlight: false,
        showTopAura: false,
        shadows: style?.elev2Shadows,
        fallbackDecoration: BoxDecoration(
          // The editor's (see ChatComposer).
          color: AppColors.bubbleFill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.bubbleBorder()),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: UserMessageViewer.maxHeight(context),
          ),
          // A slim bar, as the editor's.
          child: ScrollbarTheme(
            data: ScrollbarTheme.of(context).copyWith(
              thickness: const WidgetStatePropertyAll(4),
              crossAxisMargin: 3,
            ),
            child: Scrollbar(
              controller: controller,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context)
                    .copyWith(scrollbars: false),
                child: _buildViewerContent(
                  context,
                  text: text,
                  vocabulary: vocabulary,
                  images: images,
                  controller: controller,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _viewerLineCap = 20000;

  Widget _buildViewerContent(
    BuildContext context, {
    required String text,
    required ComposerVocabulary vocabulary,
    required List<ImageAttachment> images,
    required ScrollController? controller,
  }) {
    final (:body, :references) = splitCodeAppendix(text);
    if (_isMassiveBody(body)) {
      final lines = body.split('\n');
      return SelectionArea(
        focusNode: _selectionFocus,
        onSelectionChanged: (content) => _selectedPlain = content?.plainText,
        child: ListView.builder(
          key: _contentKey,
          controller: controller,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          itemCount: lines.length,
          itemBuilder: (context, index) {
            final line = lines[index];
            final shown = line.length > _viewerLineCap
                ? '${line.substring(0, _viewerLineCap)}…'
                : line;
            return Text(shown, style: _messageStyle);
          },
        ),
      );
    }
    return SingleChildScrollView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
      // Its own selection: not the history's.
      child: SelectionArea(
        focusNode: _selectionFocus,
        onSelectionChanged: (content) => _selectedPlain = content?.plainText,
        child: InlineCodeText(
          _messageSpan(text, vocabulary, images),
          key: _contentKey,
        ),
      ),
    );
  }
}

/// Shows [child] in full up to [collapseAbove]; beyond that, only its top
/// [collapsedHeight], fading out subtly through its alpha at the bottom.
/// Decided in layout, so a long message never shows a frame at full height first.
class _Collapsed extends SingleChildRenderObjectWidget {
  const _Collapsed({
    required this.shrinkWrap,
    required this.collapsedHeight,
    required this.collapseAbove,
    required Widget child,
  }) : super(child: child);

  /// As wide as the text, rather than as the room it has.
  final bool shrinkWrap;
  final double collapsedHeight;
  final double collapseAbove;

  @override
  _RenderCollapsed createRenderObject(BuildContext context) =>
      _RenderCollapsed(shrinkWrap, collapsedHeight, collapseAbove);

  @override
  void updateRenderObject(BuildContext context, _RenderCollapsed renderObject) {
    renderObject
      ..shrinkWrap = shrinkWrap
      ..collapsedHeight = collapsedHeight
      ..collapseAbove = collapseAbove;
  }
}

class _RenderCollapsed extends RenderProxyBox {
  _RenderCollapsed(
    this._shrinkWrap,
    this._collapsedHeight,
    this._collapseAbove,
  );

  bool _shrinkWrap;
  set shrinkWrap(bool value) {
    if (value == _shrinkWrap) return;
    _shrinkWrap = value;
    markNeedsLayout();
  }

  double _collapsedHeight;
  set collapsedHeight(double value) {
    if (value == _collapsedHeight) return;
    _collapsedHeight = value;
    markNeedsLayout();
  }

  double _collapseAbove;
  set collapseAbove(double value) {
    if (value == _collapseAbove) return;
    _collapseAbove = value;
    markNeedsLayout();
  }

  /// Height of the subtle bottom fade mask over which the clipped text fades.
  static const _fadeHeight = 20.0;

  /// How far the mask reaches past the clipped text, into the bubble's bottom
  /// padding so sub-pixel clip edges never leak full-strength glyph slivers.
  static const _maskOvershoot = 2.0;

  /// Slight upward offset so the eased tail reaches zero alpha right at the
  /// bottom clip edge.
  static const _fadeOffset = 2.0;

  bool _collapsed = false;

  final _maskLayer = LayerHandle<ShaderMaskLayer>();
  ui.Shader? _cachedShader;
  Rect? _cachedFadeRect;

  void _releaseShader() {
    retireShader(_cachedShader);
    _cachedShader = null;
    _cachedFadeRect = null;
  }

  @override
  bool get alwaysNeedsCompositing => _collapsed;

  @override
  void detach() {
    _maskLayer.layer = null;
    _releaseShader();
    super.detach();
  }

  @override
  void dispose() {
    _maskLayer.layer = null;
    _releaseShader();
    super.dispose();
  }

  @override
  void performLayout() {
    final content = child!;
    content.layout(
      BoxConstraints(maxWidth: constraints.maxWidth),
      parentUsesSize: true,
    );
    final full = content.size.height;
    final collapsed = full > _collapseAbove;
    if (collapsed != _collapsed) {
      _collapsed = collapsed;
      markNeedsCompositingBitsUpdate();
    }
    size = constraints.constrain(
      Size(
        _shrinkWrap ? content.size.width : constraints.maxWidth,
        _collapsed ? _collapsedHeight : full,
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final content = child!;
    if (!_collapsed) {
      _maskLayer.layer = null;
      _releaseShader();
      context.paintChild(content, offset);
      return;
    }
    if (size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;
    final fadeHeight = _fadeHeight.clamp(0.0, size.height);
    final fade = Rect.fromLTRB(
      0,
      size.height - fadeHeight - _fadeOffset,
      size.width,
      size.height - _fadeOffset,
    );
    if (_cachedShader == null || _cachedFadeRect != fade) {
      _releaseShader();
      _cachedFadeRect = fade;
      _cachedShader = createBottomFadeShader(fade);
    }
    _maskLayer.layer = (_maskLayer.layer ?? ShaderMaskLayer())
      ..shader = _cachedShader
      ..maskRect = offset & Size(size.width, size.height + _maskOvershoot)
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(
      _maskLayer.layer!,
      (context, offset) => context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        (context, offset) => context.paintChild(content, offset),
      ),
      offset,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    return child!.hitTest(result, position: position);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _collapsed ? Offset.zero & size : null;

  @override
  double computeMinIntrinsicWidth(double height) =>
      child!.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      child!.getMaxIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) {
    final full = child!.getMinIntrinsicHeight(width);
    return full > _collapseAbove ? _collapsedHeight : full;
  }

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);
}

/// Lets its child be at most [maxWidthFactor] of the width it is given.
class _WidthFactor extends SingleChildRenderObjectWidget {
  const _WidthFactor({required this.maxWidthFactor, super.child});

  final double maxWidthFactor;

  @override
  _RenderWidthFactor createRenderObject(BuildContext context) =>
      _RenderWidthFactor(maxWidthFactor);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWidthFactor renderObject,
  ) {
    renderObject.maxWidthFactor = maxWidthFactor;
  }
}

class _RenderWidthFactor extends RenderProxyBox {
  _RenderWidthFactor(this._maxWidthFactor);

  double _maxWidthFactor;
  set maxWidthFactor(double value) {
    if (value == _maxWidthFactor) return;
    _maxWidthFactor = value;
    markNeedsLayout();
  }

  BoxConstraints _childConstraints(BoxConstraints constraints) {
    if (_maxWidthFactor == 1 || !constraints.hasBoundedWidth) {
      return constraints;
    }
    final maxWidth = constraints.maxWidth * _maxWidthFactor;
    return constraints.copyWith(
      minWidth: math.min(constraints.minWidth, maxWidth),
      maxWidth: maxWidth,
    );
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = constraints.constrain(child.size);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return constraints.constrain(
      child.getDryLayout(_childConstraints(constraints)),
    );
  }
}

/// A [UserMessageStyle.bubble] bubble's outline: its editor's corners
/// (see ChatComposer), and a tail hooked out of its bottom right, toward
/// its sender, as a chat's. The tail takes a strip at the right
/// ([dimensions]), the body the rest.
class _MessageShape extends OutlinedBorder {
  const _MessageShape({super.side});

  static const radius = 10.0;
  static const tailWidth = 7.0;

  @override
  EdgeInsetsGeometry get dimensions => const EdgeInsets.only(right: tailWidth);

  @override
  _MessageShape copyWith({BorderSide? side}) =>
      _MessageShape(side: side ?? this.side);

  @override
  ShapeBorder scale(double t) => _MessageShape(side: side.scale(t));

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _path(rect.deflate(side.strokeInset));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  /// The outline in [rect], with [tail] of the tail (0: none, a rounded
  /// rectangle's corner in its place) and corners of [radius].
  static Path _path(Rect rect, {double tail = 1, double radius = radius}) {
    final r = radius;
    final Rect(:left, :top, :right, :bottom) = rect;
    final body = right - tailWidth * tail;
    // The bottom right corner, from the body's side, as three curves: the
    // tail's (down the body's side and out to its tip, back under it, up
    // into the body and round the rest of the corner)...
    final p0 = Offset(body - 3.5, bottom - 2.5);
    final q = Offset(body - 6, bottom);
    final p1 = Offset(body - r, bottom);
    final hooked = [
      Offset(body, bottom - 6),
      Offset(body + 2, bottom - 1),
      Offset(body + tailWidth, bottom),
      Offset(body + tailWidth - 4, bottom + 0.5),
      Offset(body - 1, bottom - 0.5),
      p0,
      p0 + (q - p0) * (2 / 3),
      p1 + (q - p1) * (2 / 3),
      p1,
    ];
    // ...or a plain corner's: on down the side, and its arc in two halves.
    final center = Offset(body - r, bottom - r);
    final h = 0.26521 * r;
    const s = math.sqrt1_2;
    final middle = center + Offset(r * s, r * s);
    final end = Offset(body - r, bottom);
    final plain = [
      Offset(body, bottom - 16 + (16 - r) / 3),
      Offset(body, bottom - 16 + (16 - r) * 2 / 3),
      Offset(body, bottom - r),
      Offset(body, bottom - r + h),
      middle + Offset(h * s, -h * s),
      middle,
      middle + Offset(-h * s, h * s),
      end + Offset(h, 0),
      end,
    ];
    final corner = [
      for (var i = 0; i < hooked.length; i++)
        Offset.lerp(plain[i], hooked[i], tail)!,
    ];
    final path = Path()
      ..moveTo(left + r, top)
      ..lineTo(body - r, top);
    addOpticalQuarterArc(
      path,
      body - r,
      top + r,
      r,
      r,
      -math.pi * 0.5,
      body,
      top + r,
    );
    path.lineTo(body, bottom - 16);
    for (var i = 0; i < corner.length; i += 3) {
      path.cubicTo(
        corner[i].dx,
        corner[i].dy,
        corner[i + 1].dx,
        corner[i + 1].dy,
        corner[i + 2].dx,
        corner[i + 2].dy,
      );
    }
    path.lineTo(left + r, bottom);
    addOpticalQuarterArc(
      path,
      left + r,
      bottom - r,
      r,
      r,
      math.pi * 0.5,
      left,
      bottom - r,
    );
    path.lineTo(left, top + r);
    addOpticalQuarterArc(path, left + r, top + r, r, r, math.pi, left + r, top);
    return path..close();
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    canvas.drawPath(_path(rect.deflate(side.width / 2)), side.toPaint());
  }

  @override
  bool operator ==(Object other) =>
      other is _MessageShape && other.side == side;

  @override
  int get hashCode => side.hashCode;
}

/// Paints a user message bubble (tailed or plain) with outset shadows,
/// vertical obsidian depth gradient, inner top bezel highlight, and 1px
/// hairline rim.
class _OpticalBubbleDecoration extends Decoration {
  const _OpticalBubbleDecoration(
    this.style, {
    required this.fitted,
    this.radius = UserMessageBubble.radius,
  });

  final ThemeSurfaceStyle style;
  final bool fitted;
  final double radius;

  @override
  EdgeInsetsGeometry get padding => fitted
      ? const EdgeInsets.only(right: _MessageShape.tailWidth)
      : EdgeInsets.zero;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _OpticalBubbleBoxPainter(style, fitted: fitted, radius: radius);

  @override
  bool operator ==(Object other) =>
      other is _OpticalBubbleDecoration &&
      other.style == style &&
      other.fitted == fitted &&
      other.radius == radius;

  @override
  int get hashCode => Object.hash(style, fitted, radius);
}

class _OpticalBubbleBoxPainter extends BoxPainter {
  _OpticalBubbleBoxPainter(
    this.style, {
    required this.fitted,
    required this.radius,
  });

  final ThemeSurfaceStyle style;
  final bool fitted;
  final double radius;

  static final _fillP = Paint();
  static final _rimP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  static final _lineP = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;

  static Path _outerPathFor(Rect rect) => _MessageShape._path(rect);

  static Path _shadowPathFor(BoxShadow s, Rect rect) {
    final shifted = rect.shift(s.offset).inflate(s.spreadRadius);
    return shifted.width <= _MessageShape.tailWidth + 4 || shifted.height <= 4
        ? Path()
        : _MessageShape._path(shifted);
  }

  static const _tailedShadowShape = OpticalShadowShape(
    tag: _MessageShape,
    cornerInsets: EdgeInsets.fromLTRB(
      _MessageShape.radius,
      _MessageShape.radius,
      _MessageShape.radius + _MessageShape.tailWidth,
      16.0,
    ),
    edgeBandInsets: EdgeInsets.fromLTRB(
      1.0,
      1.0,
      _MessageShape.tailWidth + 1.0,
      1.0,
    ),
    extraPad: EdgeInsets.only(bottom: 1.0),
    innerPath: _outerPathFor,
    shadowPath: _shadowPathFor,
  );

  Size? _cachedSize;
  double? _cachedRimStroke;
  double? _shaderHeight;
  Path? _outerPath;
  Path? _rimPath;
  Shader? _fillShader;
  Shader? _rimShader;
  Shader? _topGlowShader;
  (double, double, int, int, double)? _topGlowKey;

  static Shader _vShader(double height, Color top, Color bottom) =>
      LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      ).createShader(Rect.fromLTWH(0, 0, 1, height));

  void _disposeShaders() {
    _fillShader?.dispose();
    _rimShader?.dispose();
    _topGlowShader?.dispose();
    _fillShader = _rimShader = _topGlowShader = null;
    _shaderHeight = null;
    _topGlowKey = null;
  }

  @override
  void dispose() {
    _disposeShaders();
    super.dispose();
  }

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null ||
        size.isEmpty ||
        !size.width.isFinite ||
        !size.height.isFinite) {
      return;
    }
    final rect = Offset.zero & size;
    final dpr = configuration.devicePixelRatio;
    final rimStroke = style.rimStrokeWidthFor(dpr ?? 2.0);
    final rimHalf = rimStroke * 0.5;
    if (_fillShader == null ||
        _rimShader == null ||
        _shaderHeight != size.height) {
      _disposeShaders();
      _shaderHeight = size.height;
      _fillShader = _vShader(
        size.height,
        style.bubbleSurfaceTop,
        style.bubbleSurfaceBottom,
      );
      _rimShader = _vShader(
        size.height,
        style.bubbleRimTop,
        style.bubbleRimBottom,
      );
    }
    _fillP.shader = _fillShader;
    _rimP
      ..strokeWidth = rimStroke
      ..shader = _rimShader;
    try {
      canvas
        ..save()
        ..translate(offset.dx, offset.dy);
      final right = fitted ? size.width - _MessageShape.tailWidth : size.width;
      final inset = fitted
          ? _MessageShape.radius * 0.85
          : math.max(radius * 0.7, 3.0);
      if (fitted) {
        if (_cachedSize != size ||
            _cachedRimStroke != rimStroke ||
            _outerPath == null ||
            _rimPath == null) {
          _cachedSize = size;
          _cachedRimStroke = rimStroke;
          _outerPath = _MessageShape._path(rect);
          _rimPath = _MessageShape._path(rect.deflate(rimHalf));
        }
        final outerPath = _outerPath!;
        paintOpticalOutsetPathShadows(
          canvas,
          outerPath,
          rect,
          style.elev2Shadows,
          sliceShape: _tailedShadowShape,
          devicePixelRatio: dpr,
        );
        canvas
          ..drawPath(outerPath, _fillP)
          ..drawPath(_rimPath!, _rimP);
      } else {
        final r = BorderRadius.all(Radius.circular(radius));
        paintOpticalOutsetShadows(
          canvas,
          size,
          borderRadius: r,
          shadows: style.elev2Shadows,
          devicePixelRatio: dpr,
        );
        final rr = r.toRRect(rect);
        canvas
          ..drawRRect(rr, _fillP)
          ..drawRRect(rr.deflate(rimHalf), _rimP);
      }
      if (right - inset * 2 > 6 && style.innerTopHighlightColor.a > 0.001) {
        final core = style.innerTopHighlightColor;
        final flank = style.topHighlightFlankColor.a > 0.001
            ? style.topHighlightFlankColor.withValues(
                alpha: (style.topHighlightFlankColor.a * 0.85).clamp(0.0, 1.0),
              )
            : core.withValues(alpha: core.a * 0.55);
        final clear = flank.withValues(alpha: 0);
        final x1 = inset;
        final x2 = right - inset;
        final key = (x1, x2, core.toARGB32(), flank.toARGB32(), rimHalf);
        if (_topGlowShader == null || _topGlowKey != key) {
          _topGlowShader?.dispose();
          _topGlowKey = key;
          _topGlowShader = LinearGradient(
            colors: [clear, flank, core, flank, clear],
            stops: const [0.0, 0.24, 0.50, 0.76, 1.0],
          ).createShader(Rect.fromLTRB(x1, 0, x2, 1));
        }
        _lineP
          ..strokeWidth = rimStroke
          ..shader = _topGlowShader;
        try {
          canvas.drawLine(Offset(x1, rimHalf), Offset(x2, rimHalf), _lineP);
        } finally {
          _lineP.shader = null;
        }
      }
      canvas.restore();
    } finally {
      _fillP.shader = null;
      _rimP.shader = null;
    }
  }
}

@visibleForTesting
OpticalShadowShape get debugTailedBubbleShadowShape =>
    _OpticalBubbleBoxPainter._tailedShadowShape;

@visibleForTesting
Path debugTailedBubblePath(Rect rect) => _MessageShape._path(rect);

/// A message opening for editing: its editor ([child]), in the outline of
/// the bubble it opens from ([from], see [UserMessageBubble.frameIn]), which
/// grows into the editor's own as [progress] goes from 0 to 1, the editor's
/// contents coming in. One frame, from the bubble's to the editor's, its
/// line turning to [border]; at 1, the editor's own.
///
/// [closing], it goes back the other way, over the message back in its
/// place: from a bubble, what it fills fades with the editor's contents,
/// into the message's.
class UserMessageEditMorph extends SingleChildRenderObjectWidget {
  const UserMessageEditMorph({
    super.key,
    required this.from,
    required this.progress,
    required this.border,
    this.closing = false,
    super.child,
  });

  final UserMessageFrame from;
  final double progress;
  final Color border;
  final bool closing;

  /// The editor's corners (see ChatComposer).
  static const radius = 10.0;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderEditMorph(
    from: from,
    progress: progress,
    fill: AppColors.bubbleFill,
    fromBorder: AppColors.bubbleBorder(),
    border: border,
    closing: closing,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    renderObject as _RenderEditMorph
      ..from = from
      ..progress = progress
      ..fill = AppColors.bubbleFill
      ..fromBorder = AppColors.bubbleBorder()
      ..border = border
      ..closing = closing;
  }
}

class _RenderEditMorph extends RenderProxyBox {
  _RenderEditMorph({
    required this._from,
    required this._progress,
    required this._fill,
    required this._fromBorder,
    required this._border,
    required this._closing,
  });

  UserMessageFrame _from;
  set from(UserMessageFrame value) {
    if (value == _from) return;
    _from = value;
    _fromHere = null;
    markNeedsPaint();
  }

  /// [_from]'s rect where this was first painted: it moves with this after,
  /// as the list scrolls.
  Rect? _fromHere;

  double _progress;
  set progress(double value) {
    if (value == _progress) return;
    _progress = value;
    markNeedsPaint();
  }

  Color _fill;
  set fill(Color value) {
    if (value == _fill) return;
    _fill = value;
    markNeedsPaint();
  }

  Color _fromBorder;
  set fromBorder(Color value) {
    if (value == _fromBorder) return;
    _fromBorder = value;
    markNeedsPaint();
  }

  Color _border;
  set border(Color value) {
    if (value == _border) return;
    _border = value;
    markNeedsPaint();
  }

  bool _closing;
  set closing(bool value) {
    if (value == _closing) return;
    _closing = value;
    markNeedsPaint();
  }

  final _clip = LayerHandle<ClipRRectLayer>();
  final _opacity = LayerHandle<OpacityLayer>();
  final Paint _fillPaint = Paint();
  final Paint _borderPaint = Paint()..style = PaintingStyle.stroke;

  @override
  bool get alwaysNeedsCompositing => child != null && _progress < 1;

  @override
  void paint(PaintingContext context, Offset offset) {
    final t = _progress;
    if (t >= 1 || child == null) {
      _clip.layer = null;
      _opacity.layer = null;
      super.paint(context, offset);
      return;
    }
    final from = _fromHere ??= MatrixUtils.inverseTransformRect(
      getTransformTo(null),
      _from.rect,
    );
    final rect = Rect.lerp(from, Offset.zero & size, t)!;
    final radius =
        _from.radius + (UserMessageEditMorph.radius - _from.radius) * t;
    final tail = _from.tail * (1 - t);
    final hasTail = tail > 0.001;

    // From a frame as wide as this, the editor's text is where the
    // message's was: it shows from the start. From a narrower one (a bubble)
    // it is not; it comes in over the first part of the way.
    final moves =
        from.left.abs() > 0.5 || (from.right - size.width).abs() > 0.5;
    final rawAlpha = moves
        ? (Curves.easeOut.transform(math.min(1, t * 1.5)) * 255).round()
        : 255;

    _fillPaint.color = _closing
        ? _fill.withValues(alpha: _fill.a * rawAlpha / 255)
        : _fill;
    if (hasTail) {
      context.canvas.drawPath(
        _MessageShape._path(rect, tail: tail, radius: radius).shift(offset),
        _fillPaint,
      );
    } else {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(rect.shift(offset), Radius.circular(radius)),
        _fillPaint,
      );
    }

    // On the opening frame before reveal starts (t == 0, rawAlpha == 0), paint
    // at alpha 1/255 (visually invisible) so the engine rasterizes the
    // composited editor layer and compiles its pipeline before the 220ms
    // animation clock starts. On closing at alpha 0, skip painting the child.
    final paintAlpha = !_closing && rawAlpha == 0 ? 1 : rawAlpha;
    final bodyRight = math.max(
      rect.left,
      rect.right - _MessageShape.tailWidth * tail,
    );
    final bodyRect = Rect.fromLTRB(rect.left, rect.top, bodyRight, rect.bottom);

    // Clip the editor to the bubble's analytic rounded-rect body rather than
    // the tailed cubic-bezier path: the editor never paints inside the 7px
    // tail, and ClipRRect stays on Skia/Metal's analytic hardware path without
    // triggering first-frame custom ClipPath mask/stencil PSO compilation.
    if (paintAlpha > 0 && bodyRect.width > 0 && bodyRect.height > 0) {
      final clipRRect = RRect.fromRectAndRadius(
        bodyRect,
        Radius.circular(radius),
      );
      _clip.layer = context.pushClipRRect(
        needsCompositing,
        offset,
        bodyRect,
        clipRRect,
        (context, offset) {
          if (paintAlpha == 255) {
            _opacity.layer = null;
            super.paint(context, offset);
            return;
          }
          _opacity.layer = context.pushOpacity(
            offset,
            paintAlpha,
            super.paint,
            oldLayer: _opacity.layer,
          );
        },
        oldLayer: _clip.layer,
      );
    } else {
      _clip.layer = null;
      _opacity.layer = null;
    }

    _borderPaint.color = Color.lerp(_fromBorder, _border, t)!;
    if (hasTail) {
      context.canvas.drawPath(
        _MessageShape._path(
          rect.deflate(0.5),
          tail: tail,
          radius: radius,
        ).shift(offset),
        _borderPaint,
      );
    } else {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.deflate(0.5).shift(offset),
          Radius.circular(math.max(0, radius - 0.5)),
        ),
        _borderPaint,
      );
    }
  }

  @override
  void dispose() {
    _clip.layer = null;
    _opacity.layer = null;
    super.dispose();
  }
}
