import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ClipRectLayer, LayerHandle, RenderProxyBox;
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_math_fork/tex.dart' show MacroDefinition;
import 'package:markdown/markdown.dart' as md;

import '../../theme/app_theme.dart';
import 'finite_selection_edges.dart';
import 'selectable_token.dart';
import 'will_change_paint.dart';
import '../selection/chat_selection.dart';

/// TeX in markdown, as `math` elements (their `display` attribute `block`
/// or `inline`), for [MathView] to render.
///
/// Blocks: `$$ … $$` or `\[ … \]`, on lines of their own (or one line).
class MathBlockSyntax extends md.BlockSyntax {
  const MathBlockSyntax();

  @override
  RegExp get pattern => RegExp(r'^ {0,3}(\$\$|\\\[)(.*)$');

  @override
  md.Node parse(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content)!;
    final close = match[1] == r'$$' ? r'$$' : r'\]';
    final first = match[2]!.trimRight();
    parser.advance();
    final lines = <String>[];
    if (first.endsWith(close)) {
      lines.add(first.substring(0, first.length - close.length));
    } else {
      if (first.trim().isNotEmpty) lines.add(first);
      // Unclosed (still streaming): to the end.
      while (!parser.isDone) {
        final line = parser.current.content.trimRight();
        parser.advance();
        if (line.endsWith(close)) {
          lines.add(line.substring(0, line.length - close.length));
          break;
        }
        lines.add(line);
      }
    }
    return md.Element('math', [md.Text(lines.join('\n').trim())])
      ..attributes['display'] = 'block';
  }
}

/// Inline: `$ … $`, `\( … \)`, and `$$ … $$` within a line (displayed).
/// A `$` opens only before a non-space and closes only after one, and not
/// before a digit, so prices ("$5 and $10") stay text.
class InlineMathSyntax extends md.InlineSyntax {
  InlineMathSyntax()
    : super(
        r'\$\$([^$]+?)\$\$'
        r'|\\\((.+?)\\\)'
        r'|\$(?![\s$])([^$\n]+?)(?<!\s)\$(?!\d)',
      );

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (pos >= parser.source.length) return false;
    final code = parser.source.codeUnitAt(pos);
    if (code != 0x24 /* $ */ && code != 0x5C /* \ */ ) return false;
    return super.tryMatch(parser, startMatchPos);
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final display = match[1] != null;
    parser.addNode(
      md.Element.text('math', match[1] ?? match[2] ?? match[3]!)
        ..attributes['display'] = display ? 'block' : 'inline',
    );
    return true;
  }
}

/// [tex] typeset; as its source, monospaced, when it does not parse (e.g.
/// half streamed).
class MathView extends StatelessWidget {
  const MathView(this.tex, {super.key, this.display = false});

  final String tex;
  final bool display;

  static TextStyle get _style =>
      TextStyle(color: AppColors.textPrimary, fontSize: 14.5);

  // flutter_math_fork's \operatorname handler consumes the following group with
  // greediness 1, rejecting \left, \bigl, and nested \operatorname (all
  // greediness 1). Expanding to \mathop{\mathrm{#1}} bypasses that handler
  // while keeping op spacing and script/limit attachment.
  static final _displaySettings = TexParserSettings(
    macros: {
      r'\operatorname': MacroDefinition.fromString(r'\mathop{\mathrm{#1}}'),
      r'\operatorname*': MacroDefinition.fromString(
        r'\mathop{\mathrm{#1}}\limits',
      ),
    },
  );

  static final _inlineSettings = TexParserSettings(
    macros: {
      r'\operatorname': MacroDefinition.fromString(r'\mathop{\mathrm{#1}}'),
      r'\operatorname*': MacroDefinition.fromString(r'\mathop{\mathrm{#1}}'),
    },
  );

  /// What a selection of it copies: its source, between its delimiters
  /// (#587).
  @visibleForTesting
  static String source(String tex, {required bool display}) {
    if (!display) return '\$$tex\$';
    return tex.contains('\n') ? '\$\$\n$tex\n\$\$' : '\$\$$tex\$\$';
  }

  @override
  Widget build(BuildContext context) {
    // Selected whole, as a tag is: the typeset glyphs are no text to select.
    final token = source(tex, display: display);
    final style = _style;
    final math = SelectableToken(
      text: token,
      child: ChatUnselectable(
        child: _MathIntrinsicWidth(
          signature: (token, style),
          child: Math.tex(
            tex,
            mathStyle: display ? MathStyle.display : MathStyle.text,
            settings: display ? _displaySettings : _inlineSettings,
            textStyle: style,
            onErrorFallback: (_) => Text(
              display ? tex : '\$$tex\$',
              style: AppFonts.uiCodeStyle(12.5)
                  .copyWith(color: AppColors.inlineCode),
            ),
          ),
        ),
      ),
    );
    if (!display) return math;
    // Wide formulas scroll rather than overflow.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: FiniteSelectionEdges(child: WillChangePaint(child: math)),
    );
  }
}

/// Measures [child]'s intrinsic width via an unconstrained dry layout so
/// `flutter_math_fork` formulas inside `IntrinsicColumnWidth` tables are not
/// clipped on the right.
///
/// `flutter_math_fork`'s `RenderLine._getIntrinsicSize` sums child widths
/// without `trailingMargin` (omitting TeX spacing around binary operators,
/// relations, and operator names), and `SqrtLayoutDelegate` /
/// `_RenderLayoutBuilderPreserveBaseline` return `0.0` for every intrinsic
/// dimension. `getDryLayout` walks the horizontal layout including
/// `trailingMargin`.
///
/// Nodes built via `LayoutBuilderPreserveBaseline` (`\left…\right`, `\sqrt`,
/// stretchy operators) have no child before their first real layout, so their
/// initial dry width is too small and that value stays memoized on ancestors
/// after layout. Laying out [child] unconstrained avoids `RenderLine` overflow
/// assertions, records the exact measured width for subsequent intrinsic
/// queries, and schedules one post-frame relayout when it grew past the width
/// previously reported to an enclosing table.
class _MathIntrinsicWidth extends SingleChildRenderObjectWidget {
  const _MathIntrinsicWidth({required this.signature, required super.child});

  final (String, TextStyle) signature;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMathIntrinsicWidth(signature);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMathIntrinsicWidth renderObject,
  ) {
    renderObject.signature = signature;
  }
}

class _RenderMathIntrinsicWidth extends RenderProxyBox {
  _RenderMathIntrinsicWidth(this._signature);

  (String, TextStyle) _signature;
  set signature((String, TextStyle) value) {
    if (_signature == value) return;
    _signature = value;
    _measuredWidth = null;
    _reportedIntrinsicWidth = null;
  }

  double? _measuredWidth;
  double? _reportedIntrinsicWidth;
  bool _relayoutScheduled = false;
  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();

  double _intrinsicWidth() {
    final child = this.child;
    if (child == null) return 0.0;
    final width =
        _measuredWidth ?? child.getDryLayout(const BoxConstraints()).width;
    _reportedIntrinsicWidth = width;
    return width;
  }

  @override
  double computeMinIntrinsicWidth(double height) => _intrinsicWidth();

  @override
  double computeMaxIntrinsicWidth(double height) => _intrinsicWidth();

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(const BoxConstraints(), parentUsesSize: true);
    final actual = child.size.width;
    final reported = _reportedIntrinsicWidth;
    _measuredWidth = actual;
    size = constraints.constrain(child.size);
    if (reported != null &&
        actual > reported + precisionErrorTolerance &&
        !_relayoutScheduled) {
      // Update first so a parent that ignores markNeedsLayout cannot loop.
      _reportedIntrinsicWidth = actual;
      _relayoutScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _relayoutScheduled = false;
        if (attached) markNeedsLayout();
      });
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    if (child.size.width > size.width + precisionErrorTolerance ||
        child.size.height > size.height + precisionErrorTolerance) {
      _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        super.paint,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      super.paint(context, offset);
    }
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }
}
