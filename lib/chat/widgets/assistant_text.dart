import 'package:flutter/material.dart';

import 'inline_code.dart';
import 'markdown_view.dart';

/// Splits [text] on backticks, rendering odd segments as inline code (on
/// their background in an [InlineCodeText]).
TextSpan inlineCodeSpan(String text, TextStyle style) {
  final parts = text.split('`');
  return TextSpan(
    style: style,
    children: [
      for (var i = 0; i < parts.length; i++)
        if (parts[i].isNotEmpty)
          i.isOdd
              ? InlineCodeSpan(
                  style: MarkdownView.codeStyle,
                  children: [
                    inlineCodePad,
                    TextSpan(text: parts[i]),
                    inlineCodePad,
                  ],
                )
              : TextSpan(text: parts[i]),
    ],
  );
}

/// Assistant prose, as markdown.
class AssistantText extends StatelessWidget {
  const AssistantText(
    this.text, {
    super.key,
    this.markTopBlocks = false,
    this.blockRange,
  });

  final String text;

  /// When true, wraps each top-level markdown block with a
  /// [ChatSelectionBlock] carrying its [MarkdownBlockSpan] index.
  final bool markTopBlocks;

  /// Optional inclusive top-level block slice (`start..end`) to render instead
  /// of the entire document (used when exporting a selected block range).
  final ({int start, int end})? blockRange;

  @override
  Widget build(BuildContext context) =>
      MarkdownView(text, markTopBlocks: markTopBlocks, blockRange: blockRange);
}
