import 'dart:async';

import 'package:flutter/material.dart';

import 'scroll_edge_fade.dart';

/// One line of text, cut off with an ellipsis when too long for its room;
/// while the pointer is over it (or [hovered] is true), it scrolls to show the
/// rest, back and forth, then shows its start again once the pointer leaves.
/// Without animations (the system's reduced motion), it is only cut off.
class HoverScrollText extends StatefulWidget {
  const HoverScrollText(
    this.text, {
    super.key,
    this.style,
    this.strutStyle,
    this.hovered,
    this.initialPause,
  }) : textSpan = null,
       placeholderDimensions = null;

  /// Rich single-line variant for styled spans (including [WidgetSpan]s).
  ///
  /// [text] serves as the stable content key used to detect text changes
  /// without resetting scroll on unrelated rebuilds. Pass
  /// [placeholderDimensions] matching any [WidgetSpan]s in [textSpan] so
  /// overflow measurement accounts for inline widgets.
  const HoverScrollText.rich(
    InlineSpan this.textSpan, {
    super.key,
    required this.text,
    this.placeholderDimensions,
    this.style,
    this.strutStyle,
    this.hovered,
    this.initialPause,
  });

  final String text;
  final InlineSpan? textSpan;
  final List<PlaceholderDimensions>? placeholderDimensions;
  final TextStyle? style;
  final StrutStyle? strutStyle;

  /// Optional external hover state (e.g. an enclosing row's hover). When null,
  /// tracks pointer hover on the text itself.
  final bool? hovered;

  /// Optional pause before the very first scroll starts after hover begins;
  /// defaults to [pause]. Pass [Duration.zero] to begin scrolling immediately.
  final Duration? initialPause;

  /// How fast it scrolls, in logical pixels a second.
  static const speed = 40.0;

  /// How long it rests at each end.
  static const pause = Duration(milliseconds: 900);

  @override
  State<HoverScrollText> createState() => _HoverScrollTextState();
}

class _HoverScrollTextState extends State<HoverScrollText> {
  final ScrollController _scroll = ScrollController();
  bool _selfHovered = false;

  /// Counts the hovers: a scroll begun for one ends as it ends.
  int _run = 0;

  /// The rest at an end before the next scroll.
  Timer? _rest;

  bool get _active => widget.hovered ?? _selfHovered;

  @override
  void initState() {
    super.initState();
    if (widget.hovered == true) {
      final run = _run;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.hovered != true) return;
        if (MediaQuery.disableAnimationsOf(context)) return;
        _next(run, delay: widget.initialPause ?? HoverScrollText.pause);
      });
    }
  }

  @override
  void didUpdateWidget(HoverScrollText old) {
    super.didUpdateWidget(old);
    final wasActive = old.hovered ?? _selfHovered;
    if (widget.hovered != null && _selfHovered) _selfHovered = false;
    final nowActive = _active;
    if (nowActive && (!wasActive || old.text != widget.text)) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _start();
    } else if (!nowActive && wasActive) {
      _stop();
    }
  }

  @override
  void dispose() {
    _stop();
    _scroll.dispose();
    super.dispose();
  }

  void _stop() {
    _run++;
    _rest?.cancel();
    _rest = null;
  }

  void _start() {
    if (MediaQuery.disableAnimationsOf(context)) return;
    _stop();
    final run = _run;
    // Once the scrolling text is laid out.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _next(run, delay: widget.initialPause ?? HoverScrollText.pause),
    );
  }

  void _enter() {
    if (MediaQuery.disableAnimationsOf(context)) return;
    setState(() => _selfHovered = true);
    _start();
  }

  void _exit() {
    _stop();
    if (_selfHovered) setState(() => _selfHovered = false);
  }

  /// Rests, then scrolls to the other end, and so on while [run] goes.
  void _next(int run, {Duration delay = HoverScrollText.pause}) {
    bool going() => mounted && run == _run && _scroll.hasClients;
    if (!going()) return;
    Future<void> scroll() async {
      if (!going()) return;
      final end = _scroll.position.maxScrollExtent;
      if (end <= 0) return;
      final at = _scroll.offset;
      final to = at < end / 2 ? end : 0.0;
      final ms = ((to - at).abs() / HoverScrollText.speed * 1000).round();
      if (ms <= 0) return;
      await _scroll.animateTo(
        to,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      );
      _next(run);
    }

    if (delay == Duration.zero) {
      unawaited(scroll());
    } else {
      _rest = Timer(delay, scroll);
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final animationsOff = MediaQuery.disableAnimationsOf(context);
    final InlineSpan measureSpan = widget.textSpan != null
        ? TextSpan(style: style, children: [widget.textSpan!])
        : TextSpan(text: widget.text, style: style);
    Widget buildText({required bool ellipsis}) => switch (widget.textSpan) {
      final rich? => Text.rich(
        rich,
        maxLines: 1,
        softWrap: false,
        overflow: ellipsis ? TextOverflow.ellipsis : null,
        strutStyle: widget.strutStyle,
        style: style,
      ),
      null => Text(
        widget.text,
        maxLines: 1,
        softWrap: false,
        overflow: ellipsis ? TextOverflow.ellipsis : null,
        strutStyle: widget.strutStyle,
        style: style,
      ),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: measureSpan,
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          strutStyle: widget.strutStyle,
        );
        if (widget.placeholderDimensions case final dims?) {
          painter.setPlaceholderDimensions(dims);
        }
        painter.layout();
        final overflows =
            constraints.hasBoundedWidth && painter.width > constraints.maxWidth;
        painter.dispose();
        final scrolling = _active && overflows && !animationsOff;
        final Widget text = scrolling
            ? ScrollEdgeFade(
                axis: Axis.horizontal,
                fadeLength: 14,
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  child: buildText(ellipsis: false),
                ),
              )
            : buildText(ellipsis: true);
        if (widget.hovered != null) return text;
        return MouseRegion(
          onEnter: overflows ? (_) => _enter() : null,
          onExit: (_) => _exit(),
          child: text,
        );
      },
    );
  }
}
