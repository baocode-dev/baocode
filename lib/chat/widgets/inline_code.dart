import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';
import '../../theme/theme_surface_style.dart';
import '../chat_find.dart' show ChatFindMarks;

/// Compact horizontal breathing space inside an [InlineCodeSpan] pill (~3px)
/// so the rounded chip never overlaps adjacent CJK/Latin glyphs while avoiding
/// oversized full-width monospace gaps.
const inlineCodePad = TextSpan(text: ' ', style: TextStyle(fontSize: 5.5));

/// Inline code (or another inline highlight such as `<mark>`): its text, on
/// [AppColors.inlineCodeBackground] (or [background]) painted by the
/// [InlineCodeText] it is in.
class InlineCodeSpan extends TextSpan {
  const InlineCodeSpan({
    super.text,
    super.style,
    super.children,
    super.recognizer,
    super.mouseCursor,
    this.background,
    this.horizontalPadding = 0,
  });

  /// Overrides [InlineCodeText]'s default code background when non-null.
  final Color? background;

  /// Extra horizontal backdrop padding on each side, for highlights without
  /// space padding (such as `<mark>`).
  final double horizontalPadding;
}

/// [span] as [Text.rich] does, its [InlineCodeSpan]s on their background.
///
/// Not the text's own `backgroundColor`: a paragraph paints the selection
/// under its text, and that background with the text, over the selection:
/// opaque (Dark Modern's), it hid a selected code's highlight. Painted here
/// before the paragraph, the background is under the selection instead, in
/// every theme.
class InlineCodeText extends StatelessWidget {
  const InlineCodeText(this.span, {super.key, this.maxLines, this.overflow});

  final InlineSpan span;

  /// Cut to as many lines, an ellipsis at the end by default; all of it when
  /// null.
  final int? maxLines;

  /// How visual overflow is handled when [maxLines] is set.
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final style = ThemeSurfaceStyle.current;
    return _InlineCodeBackdrop(
      color: style?.inlineCodeFillColor ?? AppColors.inlineCodeBackground,
      borderColor: style?.inlineCodeBorderColor ?? AppColors.inlineCodeBorder,
      radius: style != null
          ? const Radius.circular(4.0)
          : RenderInlineCodeBackdrop.radius,
      verticalOutset: style != null ? 1.25 : 0.0,
      child: ChatFindMarks(
        child: Text.rich(
          span,
          maxLines: maxLines,
          overflow:
              overflow ?? (maxLines == null ? null : TextOverflow.ellipsis),
        ),
      ),
    );
  }
}

class _InlineCodeBackdrop extends SingleChildRenderObjectWidget {
  const _InlineCodeBackdrop({
    required this.color,
    this.borderColor,
    required this.radius,
    this.verticalOutset = 0.0,
    required super.child,
  });

  final Color color;
  final Color? borderColor;
  final Radius radius;
  final double verticalOutset;

  @override
  RenderInlineCodeBackdrop createRenderObject(BuildContext context) =>
      RenderInlineCodeBackdrop(
        color,
        borderColor: borderColor,
        cornerRadius: radius,
        verticalOutset: verticalOutset,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderInlineCodeBackdrop renderObject,
  ) {
    renderObject
      ..color = color
      ..borderColor = borderColor
      ..cornerRadius = radius
      ..verticalOutset = verticalOutset;
  }
}

/// Paints, under its child, the background of each [InlineCodeSpan] of
/// the paragraph in it.
class RenderInlineCodeBackdrop extends RenderProxyBox {
  RenderInlineCodeBackdrop(
    this._color, {
    this._borderColor,
    this._cornerRadius = radius,
    this._verticalOutset = 0.0,
  });

  static const radius = Radius.circular(3.5);
  static final _fillPaint = Paint();
  static final _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.85;

  Color get color => _color;
  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    _cachedShapes = null;
    markNeedsPaint();
  }

  Color? get borderColor => _borderColor;
  Color? _borderColor;
  set borderColor(Color? value) {
    if (value == _borderColor) return;
    _borderColor = value;
    markNeedsPaint();
  }

  Radius get cornerRadius => _cornerRadius;
  Radius _cornerRadius;
  set cornerRadius(Radius value) {
    if (value == _cornerRadius) return;
    _cornerRadius = value;
    _cachedShapes = null;
    markNeedsPaint();
  }

  double get verticalOutset => _verticalOutset;
  double _verticalOutset;
  set verticalOutset(double value) {
    if (value == _verticalOutset) return;
    _verticalOutset = value;
    _cachedShapes = null;
    markNeedsPaint();
  }

  RenderParagraph? _cachedParagraph;
  InlineSpan? _cachedText;
  Size? _cachedParaSize;
  Matrix4? _cachedTransform;
  TextAlign? _cachedTextAlign;
  TextDirection? _cachedTextDirection;
  TextScaler? _cachedTextScaler;
  int? _cachedMaxLines;
  List<({RRect rrect, Color color, bool bordered})>? _cachedShapes;

  @override
  void detach() {
    _cachedParagraph = null;
    _cachedText = null;
    _cachedParaSize = null;
    _cachedTransform = null;
    _cachedTextAlign = null;
    _cachedTextDirection = null;
    _cachedTextScaler = null;
    _cachedMaxLines = null;
    _cachedShapes = null;
    super.detach();
  }

  /// The paragraph within: [Text] may put a mouse region around it.
  RenderParagraph? get _paragraph {
    RenderObject? node = child;
    while (node != null && node is! RenderParagraph) {
      RenderObject? only;
      node.visitChildren((c) => only ??= c);
      node = only;
    }
    return node as RenderParagraph?;
  }

  /// Where in [span]'s text each [InlineCodeSpan] is.
  static List<TextSelection> codeRanges(InlineSpan span) => [
    for (final entry in _backdropRanges(span)) entry.range,
  ];

  static List<({TextSelection range, Color? color, double horizontalPadding})>
  _backdropRanges(InlineSpan span) {
    final ranges =
        <({TextSelection range, Color? color, double horizontalPadding})>[];
    var at = 0;
    void walk(InlineSpan span) {
      switch (span) {
        case TextSpan(:final text, :final children):
          final start = at;
          final slot = span is InlineCodeSpan ? ranges.length : -1;
          if (span is InlineCodeSpan) {
            ranges.add((
              range: const TextSelection.collapsed(offset: 0),
              color: span.background,
              horizontalPadding: span.horizontalPadding,
            ));
          }
          at += text?.length ?? 0;
          children?.forEach(walk);
          if (slot != -1) {
            if (at > start) {
              ranges[slot] = (
                range: TextSelection(baseOffset: start, extentOffset: at),
                color: ranges[slot].color,
                horizontalPadding: ranges[slot].horizontalPadding,
              );
            } else {
              ranges.removeAt(slot);
            }
          }
        case PlaceholderSpan():
          // Its object replacement character.
          at += 1;
      }
    }

    walk(span);
    return ranges;
  }

  /// [range] without the spaces that pad it at either end.
  static TextSelection _trimmed(String text, TextSelection range) {
    var start = range.start;
    var end = range.end;
    while (start < end && text[start] == ' ') {
      start++;
    }
    while (end > start && text[end - 1] == ' ') {
      end--;
    }
    return TextSelection(baseOffset: start, extentOffset: end);
  }

  /// Whether [a] and [b] lie on the same line: their vertical overlap covers
  /// more than half of the shorter box, so touching lines with tall fallback
  /// glyphs stay separate.
  static bool _sameLine(Rect a, Rect b) {
    final overlap =
        (a.bottom < b.bottom ? a.bottom : b.bottom) -
        (a.top > b.top ? a.top : b.top);
    if (overlap <= 0) return false;
    final shorter = a.height < b.height ? a.height : b.height;
    return overlap > shorter * 0.5;
  }

  /// Merges [rects] on the same line (such as runs split across monospace and
  /// CJK fallback fonts, or an inline icon) into one bounding box per line.
  @visibleForTesting
  static List<Rect> mergeLineRects(Iterable<Rect> rects) {
    final merged = <Rect>[];
    for (final rect in rects) {
      if (rect.isEmpty) continue;
      if (merged.isNotEmpty && _sameLine(merged.last, rect)) {
        merged[merged.length - 1] = merged.last.expandToInclude(rect);
        continue;
      }
      final index = merged.indexWhere((line) => _sameLine(line, rect));
      if (index == -1) {
        merged.add(rect);
      } else {
        merged[index] = merged[index].expandToInclude(rect);
      }
    }
    return merged;
  }

  @override
  void performLayout() {
    _cachedShapes = null;
    super.performLayout();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_paragraph case final paragraph?) {
      final textSpan = paragraph.text;
      final paraSize = paragraph.size;
      final transform = paragraph.getTransformTo(this);
      final textAlign = paragraph.textAlign;
      final textDirection = paragraph.textDirection;
      final textScaler = paragraph.textScaler;
      final maxLines = paragraph.maxLines;
      var shapes = _cachedShapes;
      if (shapes == null ||
          !identical(_cachedParagraph, paragraph) ||
          !identical(_cachedText, textSpan) ||
          _cachedParaSize != paraSize ||
          _cachedTransform != transform ||
          _cachedTextAlign != textAlign ||
          _cachedTextDirection != textDirection ||
          _cachedTextScaler != textScaler ||
          _cachedMaxLines != maxLines) {
        shapes = _computeShapes(paragraph, textSpan, transform);
        _cachedParagraph = paragraph;
        _cachedText = textSpan;
        _cachedParaSize = paraSize;
        _cachedTransform = transform;
        _cachedTextAlign = textAlign;
        _cachedTextDirection = textDirection;
        _cachedTextScaler = textScaler;
        _cachedMaxLines = maxLines;
        _cachedShapes = shapes;
      }
      if (shapes.isNotEmpty) {
        final canvas = context.canvas;
        final borderColor = _borderColor;
        if (borderColor != null) _borderPaint.color = borderColor;
        for (final shape in shapes) {
          final rrect = shape.rrect.shift(offset);
          _fillPaint.color = shape.color;
          canvas.drawRRect(rrect, _fillPaint);
          if (borderColor != null && shape.bordered) {
            canvas.drawRRect(rrect.deflate(0.4), _borderPaint);
          }
        }
      }
    }
    super.paint(context, offset);
  }

  List<({RRect rrect, Color color, bool bordered})> _computeShapes(
    RenderParagraph paragraph,
    InlineSpan textSpan,
    Matrix4 transform,
  ) {
    final ranges = _backdropRanges(textSpan);
    if (ranges.isEmpty) return const [];
    final text = textSpan.toPlainText(includeSemanticsLabels: false);
    // When clamped by maxLines, skip spans past the last laid-out character so
    // huge messages with thousands of backticks do not query offscreen boxes.
    final visibleEnd = paragraph.maxLines != null
        ? paragraph
              .getPositionForOffset(
                Offset(paragraph.size.width, paragraph.size.height),
              )
              .offset
        : text.length;
    final shapes = <({RRect rrect, Color color, bool bordered})>[];
    for (final entry in ranges) {
      if (entry.range.start > visibleEnd) break;
      final color = entry.color ?? _color;
      if (color.a <= 0) continue;
      final range = entry.range;
      // A line may break after the code's leading space: that space alone
      // at the end of the line above is no code, so it gets no background.
      final lines = [
        for (final box in paragraph.getBoxesForSelection(_trimmed(text, range)))
          box.toRect(),
      ];
      bool onCodeLine(Rect rect) => lines.any((line) => _sameLine(line, rect));
      final boxes = [
        for (final box in paragraph.getBoxesForSelection(range))
          if (onCodeLine(box.toRect())) box.toRect(),
      ];
      final pad = entry.horizontalPadding;
      final isCode = entry.color == null;
      final vOutset = isCode ? _verticalOutset : 0.0;
      final r = isCode ? _cornerRadius : radius;
      for (final box in mergeLineRects(boxes)) {
        var rect = MatrixUtils.transformRect(transform, box);
        if (pad > 0 || vOutset > 0) {
          rect = Rect.fromLTRB(
            rect.left - pad,
            rect.top - vOutset,
            rect.right + pad,
            rect.bottom + vOutset,
          );
        }
        shapes.add((
          rrect: RRect.fromRectAndRadius(rect, r),
          color: color,
          bordered: isCode,
        ));
      }
    }
    return shapes;
  }
}
