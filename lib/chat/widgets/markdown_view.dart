import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;

import '../../ide/ide_hover.dart';
import '../../ide/ide_quick_input.dart' show IdeKeycap;
import '../../ide/host_paths.dart';
import '../../theme/app_theme.dart';
import '../../theme/codicons.dart';
import '../../theme/material_file_icons.dart';
import '../../theme/pixel_snapped_text_scaler.dart';
import '../../theme/workbench_theme.dart' show WorkbenchThemeScope, themeColors;
import '../../workspace/editor_launcher.dart';
import '../selection/chat_selection.dart'
    show ChatSelectionBlock, ChatUnselectable, MarkdownBlockSpan;
import '../side_panel/file_link.dart';
import '../side_panel/file_link_menu.dart';
import '../composer/composer_embeds.dart' show FileImageChip;
import '../side_panel/file_open.dart';
import 'code_citation.dart';
import 'content_image.dart';
import 'hover_scrollbar.dart';
import 'inline_code.dart';
import 'lazy_segment.dart';
import 'markdown_cjk.dart';
import 'markdown_html.dart';
import 'markdown_math.dart';
import 'markdown_tags.dart';
import 'mermaid_code_block.dart';
import 'selectable_token.dart';
import 'table_selection.dart';
import 'will_change_paint.dart';

/// GitHub-flavored markdown as plain widgets (so a surrounding
/// `SelectionArea` selects and copies it): headings, paragraphs, lists
/// (and task lists), code blocks, quotes, tables, rules, and inline
/// strong, emphasis, strikethrough, code, links and TeX math.
class MarkdownView extends StatefulWidget {
  const MarkdownView(
    this.data, {
    super.key,
    this.style,
    this.markTopBlocks = false,
    this.blockRange,
  });

  final String data;

  /// [baseStyle] when null.
  final TextStyle? style;

  /// When true, wraps each visible top-level markdown block with a
  /// [ChatSelectionBlock] carrying its [MarkdownBlockSpan] so selections can
  /// snap cleanly to whole blocks.
  final bool markTopBlocks;

  /// Optional inclusive slice (`start..end`) of visible top-level blocks to
  /// render instead of the entire document (used for block-aligned snapshots).
  final ({int start, int end})? blockRange;

  static TextStyle get baseStyle =>
      TextStyle(color: AppColors.text, fontSize: 13.5, height: 1.6);

  /// Inline code's, its background painted by [InlineCodeText].
  static TextStyle get codeStyle =>
      AppFonts.uiCodeStyle(12.5).copyWith(color: AppColors.inlineCode);

  /// The block syntaxes of its own, before GFM's: code citations and TeX.
  static const blockSyntaxes = <md.BlockSyntax>[
    CodeCitationFenceSyntax(),
    MathBlockSyntax(),
  ];
  static final List<md.InlineSyntax> _inlineSyntaxes = List.unmodifiable([
    InlineMathSyntax(),
    InlineHtmlElementSyntax(),
    CjkEmphasisSyntax(),
    _SpacedLocalImageSyntax(),
    _SpacedLocalLinkSyntax(),
    _FastImageSyntax(),
    _FastLinkSyntax(),
  ]);
  static List<md.InlineSyntax> get inlineSyntaxes => _inlineSyntaxes;

  /// A document parsing as it does; one keeps the link definitions it
  /// read (see the IDE's markdown preview). The chat's has [tags] too: a
  /// block between tags as a section that folds ([TagBlockSyntax]).
  static md.Document document({bool tags = false}) => md.Document(
    extensionSet: _extensions,
    blockSyntaxes: [...blockSyntaxes, if (tags) const TagBlockSyntax()],
    inlineSyntaxes: _inlineSyntaxes,
    encodeHtml: false,
  );

  /// Image `src` attributes appearing in [markdown], in document order.
  static List<String> imageSources(String markdown) {
    if (!markdown.contains('![') && !markdown.contains('<img')) {
      return const [];
    }
    return _imageSources(document(tags: true).parse(markdown));
  }

  /// Image `src` attributes appearing in the inclusive top-level [blockRange]
  /// of [markdown] (or the whole document when [blockRange] is null).
  static List<String> imageSourcesInRange(
    String markdown, {
    ({int start, int end})? blockRange,
  }) {
    if (blockRange == null) return imageSources(markdown);
    if (!markdown.contains('![') && !markdown.contains('<img')) {
      return const [];
    }
    final nodes = _sliceTopLevelNodes(markdown, blockRange);
    return nodes.isEmpty ? const [] : _imageSources(nodes);
  }

  /// Number of visible top-level blocks in [markdown].
  @visibleForTesting
  static int topLevelBlockCount(String markdown) =>
      _allTopLevelNodes(markdown).length;

  /// Approximate character length of the inclusive top-level [range] of
  /// [markdown], used by pre-flight snapshot limits when slicing a small block
  /// range out of a very large reply.
  static int slicedTextLength(String markdown, ({int start, int end}) range) =>
      _sliceTopLevelNodes(
        markdown,
        range,
      ).fold(0, (sum, node) => sum + node.textContent.length);

  static List<md.Node> _allTopLevelNodes(String markdown) => [
    for (final seg in markdownSegments(markdown))
      for (final node in _MarkdownViewState._parse(seg, keep: false))
        if (_shows(node)) node,
  ];

  static List<md.Node> _sliceTopLevelNodes(
    String markdown,
    ({int start, int end}) range,
  ) {
    final all = _allTopLevelNodes(markdown);
    if (all.isEmpty) return const [];
    final start = range.start.clamp(0, all.length - 1);
    final end = range.end.clamp(start, all.length - 1);
    return all.sublist(start, end + 1);
  }

  static final _trailingNewlines = RegExp(r'\n+$');

  /// [markdown]'s text as a copy of it shown takes it, for what of it is
  /// not built: each block on a line of its own, a list's markers, a
  /// table's cells apart by tabs, inline code without padding spaces.
  static String copyText(String markdown) {
    final lines = <String>[];
    final line = StringBuffer();
    // A list item's marker, before the first text in it.
    String? marker;
    void end() {
      if (line.isNotEmpty) lines.add(line.toString());
      line.clear();
    }

    void write(String text) {
      if (text.isEmpty) return;
      if (marker case final pending?) {
        line.write(pending);
        marker = null;
      }
      line.write(text);
    }

    void visit(md.Node node) {
      switch (node) {
        case md.Text(:final text):
          write(
            text.contains('<!--') ? text.replaceAll(_htmlComment, '') : text,
          );
        case md.Element(tag: 'pre'):
          end();
          write(_unescape(node.textContent).replaceAll(_trailingNewlines, ''));
          end();
        case md.Element(tag: 'code'):
          write(_unescape(node.textContent));
        case md.Element(tag: 'math' || 'img' || 'input' || 'hr'):
          break;
        case md.Element(tag: TagBlockSyntax.tag, :final children):
          end();
          if (TagSection.titleOf(node) case final title?) {
            write(title);
            end();
          }
          children?.forEach(visit);
          end();
        case md.Element(tag: 'ul' || 'ol', :final children):
          end();
          final ordered = node.tag == 'ol';
          final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
          var i = 0;
          for (final item in children ?? const <md.Node>[]) {
            if (item is! md.Element || item.tag != 'li') continue;
            end();
            final task = switch (item.children?.firstOrNull) {
              md.Element(tag: 'input') => true,
              _ => false,
            };
            marker = task ? null : (ordered ? '${start + i}. ' : '• ');
            item.children?.forEach(visit);
            marker = null;
            end();
            i++;
          }
        case md.Element(tag: 'tr', :final children):
          end();
          var first = true;
          for (final cell in children ?? const <md.Node>[]) {
            if (!first) line.write('\t');
            first = false;
            if (cell is md.Element) cell.children?.forEach(visit);
          }
          end();
        case md.Element(:final tag, :final children):
          final block = _copyBlocks.contains(tag);
          if (block) end();
          children?.forEach(visit);
          if (block) end();
      }
    }

    document(tags: true).parse(markdown).forEach(visit);
    end();
    return lines.join('\n');
  }

  static final _htmlComment = RegExp(r'<!--[\s\S]*?-->');
  static const _copyBlocks = {
    'p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'li', 'blockquote', 'br', //
    'table', 'thead', 'tbody',
  };

  /// GitHub's, but struck through only between `~~`: a single `~` is how
  /// a range is written (`10-12~10-16`), and two of them on a line would
  /// strike out what is between. Also wraps blockquotes to retain their
  /// unquoted markdown source for the quote card's copy button.
  static final _extensions = md.ExtensionSet(
    [
      ...md.ExtensionSet.gitHubFlavored.blockSyntaxes,
      const _SourceBlockquoteSyntax(),
    ],
    [
      for (final syntax in md.ExtensionSet.gitHubFlavored.inlineSyntaxes)
        if (syntax is! md.StrikethroughSyntax) syntax,
      md.DelimiterSyntax(
        '~+',
        requiresDelimiterRun: true,
        allowIntraWord: true,
        startCharacter: 0x7E, // ~
        tags: [md.DelimiterTag('del', 2)],
      ),
    ],
  );

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  /// What it built last, and from what. The history rebuilds the messages
  /// it shows as a reply streams in, the pointer moves in…: parsed again,
  /// its file icons new widgets, each paragraph would be laid out anew.
  Widget? _built;
  Object? _builtFrom;

  /// A long text's segments ([markdownSegments]) as last built: as a reply
  /// streams in, only its last is parsed and built again, not the hundreds
  /// of blocks before it with every few words.
  List<_Segment> _segments = const [];
  Object? _segmentsFrom;

  /// The message's image files, for a click on one to go through them:
  /// kept up to date for the segments built before the last came.
  final List<String> _gallery = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = null;
    _segments = const [];
  }

  @override
  Widget build(BuildContext context) {
    final snapRatio = PixelSnappedTextScaler.ratioFrom(
      MediaQuery.textScalerOf(context),
    );
    final from = (
      widget.data,
      widget.style,
      widget.markTopBlocks,
      widget.blockRange,
      themeColors,
      WorkbenchThemeScope.restyles,
      snapRatio,
    );
    if (_built case final built? when from == _builtFrom) return built;
    _builtFrom = from;
    return _built = _build(context, snapRatio);
  }

  Widget _build(BuildContext context, double? snapRatio) {
    final from = (
      widget.style,
      widget.markTopBlocks,
      widget.blockRange,
      themeColors,
      WorkbenchThemeScope.restyles,
      snapRatio,
    );
    if (from != _segmentsFrom) _segments = const [];
    _segmentsFrom = from;
    if (widget.blockRange case final range?) {
      final sliced = MarkdownView._sliceTopLevelNodes(widget.data, range);
      _segments = const [];
      _gallery.clear();
      if (sliced.isEmpty) return const SizedBox.shrink();
      final files = FileOpenScope.maybeOf(context);
      if (files != null) {
        for (final src in _imageSources(sliced)) {
          if (markdownImagePath(src, files) case final path?) {
            _gallery.add(path);
          }
        }
      }
      return _buildBlocks(
        context,
        _Segment(widget.data, sliced),
        blockOffset: widget.markTopBlocks ? range.start : null,
      );
    }
    final old = _segments;
    final texts = markdownSegmentsGrown(widget.data, [
      for (final segment in old) segment.text,
    ]);
    _segments = [
      for (final (i, text) in texts.indexed)
        i < old.length && old[i].text == text
            ? old[i]
            : _Segment(text, _parse(text, keep: old.isEmpty)),
    ];
    _gallery.clear();
    final options = MarkdownOptions();
    final children = <Widget>[];
    var blockOffset = 0;
    for (final (i, segment) in _segments.indexed) {
      md.Node? first;
      var visibleCount = 0;
      for (final node in segment.nodes) {
        if (!_shows(node)) continue;
        first ??= node;
        visibleCount++;
      }
      if (first == null) continue;
      if (children.isNotEmpty) {
        children.add(SizedBox(height: _gapBefore(first, options)));
      }
      final offset = widget.markTopBlocks ? blockOffset : null;
      if (segment.widget == null || segment.blockOffset != offset) {
        segment
          ..blockOffset = offset
          ..widget = _buildBlocks(context, segment, blockOffset: offset);
      }
      final blocks = segment.widget!;
      final Widget entry = _segments.length == 1
          ? blocks
          : LazySegment(
              key: ValueKey(i),
              text: segment.text,
              keep: i == _segments.length - 1,
              child: blocks,
            );
      children.add(
        widget.markTopBlocks && _segments.length > 1
            ? ChatSelectionBlock(
                tag: MarkdownBlockSpan(
                  blockOffset,
                  blockOffset + visibleCount - 1,
                ),
                child: entry,
              )
            : entry,
      );
      blockOffset += visibleCount;
    }
    final files = FileOpenScope.maybeOf(context);
    if (files != null) {
      for (final segment in _segments) {
        for (final src in _imageSources(segment.nodes)) {
          if (markdownImagePath(src, files) case final path?) {
            _gallery.add(path);
          }
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  /// Segments parsed lately, by their text, the latest last: a message
  /// scrolled out of the history and back (the minimap scrubbed through
  /// it, back and forth) is not parsed again. Its nodes are only read.
  static final Map<String, List<md.Node>> _parsed = {};
  static const _parsedKept = 480;
  static const _parsedMaxChars = 2 * 1024 * 1024;
  static int _parsedChars = 0;

  /// [text] parsed, as lately if it was; kept for later if [keep] (not as a
  /// reply streams in: each would be kept a moment, the others pushed out).
  static List<md.Node> _parse(String text, {required bool keep}) {
    if (_parsed.remove(text) case final nodes?) return _parsed[text] = nodes;
    final nodes = MarkdownView.document(tags: true).parse(text);
    if (endsInOpenFence(text)) _markWriting(nodes);
    if (keep && text.length <= _parsedMaxChars ~/ 4) {
      _parsed[text] = nodes;
      _parsedChars += text.length;
      while (_parsed.length > _parsedKept || _parsedChars > _parsedMaxChars) {
        final oldest = _parsed.keys.first;
        _parsed.remove(oldest);
        _parsedChars -= oldest.length;
      }
    }
    return nodes;
  }

  Widget _buildBlocks(
    BuildContext context,
    _Segment segment, {
    int? blockOffset,
  }) {
    final _Segment(text: data, :nodes) = segment;
    final style = widget.style;
    final baseStyle = MarkdownView.baseStyle;
    // In a chat whose files open (see FileOpenScope): links to them, and
    // inline code naming one once it is known to be there.
    final files = FileOpenScope.maybeOf(context);
    if (files == null) {
      return MarkdownBlocks(
        nodes: nodes,
        style: style ?? baseStyle,
        blockOffset: blockOffset,
      );
    }
    Widget? icon(FileLink? link) {
      // Another machine's (see FileLink.machine): not looked for here.
      if (link != null && link.machine != null) {
        return _isFolder(link.path, null)
            ? FolderIcon(link.path, size: _fileIconSize)
            : FileIcon(link.path, size: _fileIconSize);
      }
      final path = link == null ? null : files.resolve(link.path);
      if (path == null) return null;
      return _isFolder(link!.path, files.existence.known(path))
          ? FolderIcon(path, size: _fileIconSize)
          : FileIcon(path, size: _fileIconSize);
    }

    final gallery = _gallery;
    final options = MarkdownOptions(
      link: (href) =>
          _linkRecognizer(href) ?? files.linkRecognizer(href, context: context),
      code: (code) => files.codeRecognizer(code, context: context),
      linkIcon: (href) => icon(FileLink.parseHref(href)),
      codeIcon: (code) => icon(FileLink.parseText(code)),
      // An image as an attached one's tag.
      fileTag: (href, label) {
        final link = FileLink.parseHref(href);
        final path = link == null || link.range != null || link.machine != null
            ? null
            : files.resolveShown(link.path);
        if (path == null || !files.showsImage(path)) return null;
        return FileImageChip.span(
          path: path,
          label: label.trim().isEmpty
              ? (files.paths ?? p.context).basename(path)
              : label.trim(),
          files: files,
          textStyle: style ?? baseStyle,
        );
      },
      // An image file as it is; the others of the message a click away.
      image: (src, alt, title, {width, height}) {
        final path = markdownImagePath(src, files);
        if (path == null) return _imageLink(src, alt);
        return MarkdownImage(
          path: path,
          alt: alt,
          files: files,
          gallery: gallery,
        );
      },
    );
    Widget blocks(BuildContext context) => MarkdownBlocks(
      nodes: nodes,
      style: style ?? baseStyle,
      options: options,
      blockOffset: blockOffset,
    );
    // Code is a link, and a link's icon a file's, once the file (or the
    // folder) is found.
    if (!data.contains('`') && !data.contains('](')) return blocks(context);
    return ListenableBuilder(
      listenable: switch (files.folders) {
        final folders? => Listenable.merge([files.existence, folders]),
        null => files.existence,
      },
      builder: (context, _) => blocks(context),
    );
  }
}

/// [data] cut into segments to parse each on its own, the same blocks as
/// all of it parsed at once: at a blank line, before a line at its start
/// that begins a block of its own (not a list's item, which may belong to
/// the list before), outside code, math, tag sections and HTML comments,
/// once a segment has [_segmentLength] characters. A line still being
/// written (the last) is never cut before. Footnotes and link definitions,
/// which reach across the whole, leave it whole.
@visibleForTesting
List<String> markdownSegments(String data) =>
    _whole(data) ? [data] : _cut(data, 0);

/// [data]'s segments, as [markdownSegments] cuts it, [before] its segments
/// as last cut: those but the last kept, not cut again, when [data] begins
/// with them (a reply streaming on); only what follows is cut.
@visibleForTesting
List<String> markdownSegmentsGrown(String data, List<String> before) {
  if (before.length > 1 && !_whole(data)) {
    var at = 0;
    var same = true;
    for (var i = 0; same && i < before.length - 1; i++) {
      same = data.startsWith(before[i], at);
      at += before[i].length;
    }
    if (same) {
      return [...before.take(before.length - 1), ..._cut(data, at)];
    }
  }
  return markdownSegments(data);
}

/// Whether [data] is parsed whole: short, or with what reaches across it.
bool _whole(String data) =>
    data.length < 2 * _segmentLength ||
    data.contains('[^') ||
    _linkDefinition.hasMatch(data);

/// The segments of [data] from [from], where one begins (or 0).
List<String> _cut(String data, int from) {
  final segments = <String>[];
  var start = from;
  var at = from;
  var blankBefore = false;
  String? fence;
  String? mathClose;
  var comment = false;
  // The tag sections and HTML blocks open, innermost last: by their tag,
  // and whether it is a section's (closed on a line of its own).
  final tags = <(String, bool)>[];
  while (true) {
    final end = data.indexOf('\n', at);
    if (end == -1) break;
    final line = data.substring(at, end);
    final open = fence == null && mathClose == null && !comment && tags.isEmpty;
    if (open &&
        blankBefore &&
        at - start >= _segmentLength &&
        _startsOwnBlock(line)) {
      segments.add(data.substring(start, at));
      start = at;
    }
    if (fence != null) {
      final closing = _fenceLine.firstMatch(line);
      if (closing != null &&
          closing[2] == null &&
          closing[1]![0] == fence[0] &&
          closing[1]!.length >= fence.length) {
        fence = null;
      }
    } else if (mathClose != null) {
      if (line.trimRight().endsWith(mathClose)) mathClose = null;
    } else if (comment) {
      if (line.contains('-->')) comment = false;
    } else if (_fenceLine.firstMatch(line) case final opening?
        // A backtick fence's info has no backtick: else inline code.
        when opening[1]![0] == '~' || !(opening[2] ?? '').contains('`')) {
      fence = opening[1];
    } else if (_mathOpening.firstMatch(line) case final opening?) {
      final close = opening[1] == r'$$' ? r'$$' : r'\]';
      if (!opening[2]!.trimRight().endsWith(close)) mathClose = close;
    } else if (_tagOpening.firstMatch(line) case final opening?
        // More after it on its line: a `<details>`'s, closed there or not.
        when opening[3]!.trim().isEmpty ||
            opening[1]!.toLowerCase() == 'details') {
      final name = opening[1]!.toLowerCase();
      if (!_voidTags.contains(name) &&
          !(name == 'details' && _closes(opening[3]!, (name, true)))) {
        tags.add((name, true));
      }
    } else if (_rawHtmlOpening.firstMatch(line) case final opening?) {
      // HTML's blocks that blank lines do not end, unless closed on it.
      final name = opening[1]!.toLowerCase();
      if (!line.toLowerCase().contains('</$name')) tags.add((name, false));
    } else if (tags.isNotEmpty && _closes(line, tags.last)) {
      tags.removeLast();
    } else if (line.lastIndexOf('<!--') > line.lastIndexOf('-->')) {
      comment = true;
    }
    blankBefore = line.trim().isEmpty;
    at = end + 1;
  }
  segments.add(data.substring(start));
  return segments;
}

const _segmentLength = 2000;

/// Whether [text] ends in a fence not closed: a code block still being
/// written, as a reply streams in.
@visibleForTesting
bool endsInOpenFence(String text) {
  String? fence;
  for (final line in text.split('\n')) {
    final match = _fenceLine.firstMatch(line);
    if (match == null) continue;
    if (fence == null) {
      // A backtick fence's info has no backtick: else inline code.
      if (match[1]![0] == '~' || !(match[2] ?? '').contains('`')) {
        fence = match[1];
      }
    } else if (match[2] == null &&
        match[1]![0] == fence[0] &&
        match[1]!.length >= fence.length) {
      fence = null;
    }
  }
  return fence != null;
}

/// Marks the last code block of [nodes], the fence [endsInOpenFence] found
/// open, as still being written.
void _markWriting(List<md.Node> nodes) {
  md.Element? last;
  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'pre') last = node;
    node.children?.forEach(visit);
  }

  nodes.forEach(visit);
  last?.attributes[_writingAttribute] = '';
}

const _writingAttribute = 'data-writing';

final _linkDefinition = RegExp(r'^ {0,3}\[[^\]]+\]:', multiLine: true);

/// A fence: its run, and anything after it (none on a closing one).
final _fenceLine = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*(\S.*)?$');
final _mathOpening = RegExp(r'^ {0,3}(\$\$|\\\[)(.*)$');
final _tagOpening = RegExp(r'^ {0,3}<([A-Za-z][\w-]*)(\s[^<>]*)?>(.*)$');
final _tagClosing = RegExp(r'</([A-Za-z][\w-]*)\s*>\s*$');
final _rawHtmlOpening = RegExp(
  r'^ {0,3}<(script|pre|style|textarea)(\s|>|$)',
  caseSensitive: false,
);
const _voidTags = {
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', //
  'meta', 'source', 'track', 'wbr',
};

/// Whether [line] closes [open]: a tag section at its end
/// ([TagBlockSyntax]), an HTML block anywhere in it.
bool _closes(String line, (String, bool) open) => switch (open) {
  (final name, true) => _tagClosing.firstMatch(line)?[1]?.toLowerCase() == name,
  (final name, false) => line.toLowerCase().contains('</$name'),
};
final _listItem = RegExp(r'^([-*+]|\d{1,9}[.)])(\s|$)');

bool _startsOwnBlock(String line) =>
    line.isNotEmpty &&
    line[0] != ' ' &&
    line[0] != '\t' &&
    line[0] != '<' &&
    !_listItem.hasMatch(line);

class _Segment {
  _Segment(this.text, this.nodes);

  final String text;
  final List<md.Node> nodes;
  int? blockOffset;
  Widget? widget;
}

/// Whether [MarkdownBlocks] shows [node] as a block.
bool _shows(md.Node node) => switch (node) {
  md.Text(:final text) => text.trim().isNotEmpty && !isHtmlComment(text),
  md.Element() => true,
  _ => false,
};

/// The space before [node] after another block.
double _gapBefore(md.Node node, MarkdownOptions options) => switch (node) {
  md.Element(tag: 'h1' || 'h2' || 'h3') => options.headingGap,
  _ => options.gap,
};

/// The `src` of each image in [nodes], in the order they come.
List<String> _imageSources(List<md.Node> nodes) {
  final sources = <String>[];
  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'img') sources.add(_unescape(node.attributes['src'] ?? ''));
    node.children?.forEach(visit);
  }

  nodes.forEach(visit);
  return sources;
}

/// An image the chat does not show (one on the web: its address could
/// tell a server what the agent read): its alt text, a link to it.
Widget _imageLink(String src, String alt) {
  final label = '[${alt.isEmpty ? 'image' : alt}]';
  final recognizer = _linkRecognizer(src);
  if (recognizer is! TapGestureRecognizer) {
    return Text(label, style: TextStyle(color: AppColors.textMuted));
  }
  return MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      onTap: recognizer.onTap,
      child: IdeHover(
        message: src,
        child: Text(label, style: TextStyle(color: AppColors.accent)),
      ),
    ),
  );
}

/// How [MarkdownBlocks] draws and what its links, images and task boxes
/// do: as the chat's by default.
@immutable
class MarkdownOptions {
  const MarkdownOptions({
    this.headingSizes = const [19, 17, 15, 13.5, 13.5, 13.5],
    this.headingRules = false,
    this.gap = 8,
    this.headingGap = 12,
    this.link,
    this.code,
    this.linkIcon,
    this.codeIcon,
    this.fileTag,
    this.image,
    this.onToggleTask,
  });

  /// `h1` to `h6`'s font sizes.
  final List<double> headingSizes;

  /// Whether `h1` and `h2` have a line under them, as GitHub's.
  final bool headingRules;

  /// The space between blocks, and before and after a heading.
  final double gap;
  final double headingGap;

  /// What a tap on a link to `href` does; web and mail links open in the
  /// browser when null, others nothing.
  final GestureRecognizer? Function(String? href)? link;

  /// What a tap on inline code does (it names a file, say); nothing when
  /// null, or it gives none.
  final GestureRecognizer? Function(String code)? code;

  /// What is drawn before a link to `href` (or inline code, see [code]):
  /// the icon of the file or folder it opens, say; nothing when null.
  final Widget? Function(String? href)? linkIcon;
  final Widget? Function(String code)? codeIcon;

  /// What a link to `href` labeled [label] shows in its place, as a tag:
  /// an image file's, say; the link when null, or it gives none.
  final InlineSpan? Function(String? href, String label)? fileTag;

  /// An image (`![alt](src "title")`, or HTML's with its [width] and
  /// [height] in pixels); its alt text in brackets when null.
  final Widget Function(
    String src,
    String alt,
    String? title, {
    double? width,
    double? height,
  })?
  image;

  /// Called with a task list box's number (see [numberTasks]) when it is
  /// clicked; the boxes are only drawn when null.
  final ValueChanged<int>? onToggleTask;
}

/// Numbers the task list boxes of [nodes], in the order their lines come,
/// for [MarkdownOptions.onToggleTask].
void numberTasks(List<md.Node> nodes) {
  var count = 0;
  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'input') node.attributes[_taskAttribute] = '${count++}';
    node.children?.forEach(visit);
  }

  nodes.forEach(visit);
}

const _taskAttribute = 'data-task';

/// Parsed markdown ([MarkdownView.document]) as widgets.
class MarkdownBlocks extends StatelessWidget {
  const MarkdownBlocks({
    super.key,
    required this.nodes,
    required this.style,
    this.options = const MarkdownOptions(),
    this.blockOffset,
  });

  final List<md.Node> nodes;
  final TextStyle style;
  final MarkdownOptions options;

  /// When non-null, wraps each emitted top-level block with a
  /// [ChatSelectionBlock] carrying `MarkdownBlockSpan(index, index)` starting
  /// at [blockOffset]. Nested blocks (inside quotes or tag sections) leave
  /// this null so they belong to their enclosing top-level block.
  final int? blockOffset;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final snappedStyle = PixelSnappedTextScaler.snapLineHeight(style, scaler);
    final children = <Widget>[];
    var blockIndex = blockOffset;
    for (final node in nodes) {
      final block = _block(node, snappedStyle, options, scaler);
      if (block == null) continue;
      if (children.isNotEmpty) children.add(SizedBox(height: _gap(node)));
      if (blockIndex != null) {
        children.add(
          ChatSelectionBlock(
            tag: MarkdownBlockSpan(blockIndex, blockIndex),
            child: block,
          ),
        );
        blockIndex++;
      } else {
        children.add(block);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  double _gap(md.Node node) => _gapBefore(node, options);
}

Widget? _block(
  md.Node node,
  TextStyle style,
  MarkdownOptions options,
  TextScaler scaler,
) {
  if (node is md.Text) {
    if (node.text.trim().isEmpty || isHtmlComment(node.text)) return null;
    return Text.rich(TextSpan(style: style, text: node.text));
  }
  if (node is! md.Element) return null;
  switch (node.tag) {
    case 'math':
      return MathView(node.textContent, display: true);
    case 'p':
      return InlineCodeText(
        _inlines(node.children ?? const [], style, options),
      );
    case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
      final level = int.parse(node.tag.substring(1));
      final headingStyle = PixelSnappedTextScaler.snapLineHeight(
        style.copyWith(
          color: AppColors.textPrimary,
          fontSize: options.headingSizes[level - 1],
          fontWeight: FontWeight.w600,
          height: 1.4,
        ),
        scaler,
      );
      final heading = Padding(
        padding: const EdgeInsets.only(top: 2),
        child: InlineCodeText(
          _inlines(node.children ?? const [], headingStyle, options),
        ),
      );
      if (!options.headingRules || level > 2) return heading;
      return Container(
        padding: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.partBorder)),
        ),
        child: heading,
      );
    case 'ul' || 'ol':
      return _List(node: node, style: style, options: options);
    case 'pre':
      final code = node.children?.firstOrNull;
      final text = code is md.Element ? code.textContent : node.textContent;
      final language = code is md.Element
          ? code.attributes['class']?.replaceFirst('language-', '')
          : null;
      final body = text.endsWith('\n')
          ? text.substring(0, text.length - 1)
          : text;
      if (CodeCitation.parse(language) case final citation?) {
        return CodeCitationCard(citation: citation, code: body);
      }
      // `python title="a.py"`: the language is the first word.
      final name = language?.trim().split(RegExp(r'\s')).first;
      if (name?.toLowerCase() == 'mermaid') {
        return MermaidCodeBlock(
          code: body,
          writing: node.attributes.containsKey(_writingAttribute),
        );
      }
      return MarkdownCodeBlock(
        code: body,
        language: name == null || name.isEmpty ? null : name,
      );
    case 'blockquote':
      final children = node.children ?? const <md.Node>[];
      return MarkdownQuoteBlock(
        // Its inner markdown (outer `>` stripped), falling back to rendered
        // text if the node did not come from [MarkdownView.document].
        text:
            _blockquoteSource[node] ??
            children.map((child) => child.textContent).join('\n\n'),
        child: MarkdownBlocks(
          nodes: children,
          style: style.copyWith(color: AppColors.textMuted),
          options: options,
        ),
      );
    case 'hr':
      // As upstream's chat: the separator's color, faint.
      final separator = themeColors['textSeparator.foreground'];
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: Divider(
          height: 1,
          color: separator.withValues(alpha: separator.a * 0.33),
        ),
      );
    case 'table':
      return _Table(node: node, style: style, options: options);
    case TagBlockSyntax.tag:
      return TagSection(node: node, style: style, options: options);
    default:
      return InlineCodeText(_inlines([node], style, options));
  }
}

/// A list, numbered or not, whose items may hold blocks and nested lists.
class _List extends StatelessWidget {
  const _List({required this.node, required this.style, required this.options});

  final md.Element node;
  final TextStyle style;
  final MarkdownOptions options;

  @override
  Widget build(BuildContext context) {
    final ordered = node.tag == 'ol';
    final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
    final items = [
      for (final child in node.children ?? const <md.Node>[])
        if (child is md.Element && child.tag == 'li') child,
    ];
    final scaler = MediaQuery.textScalerOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, item) in items.indexed)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: _isTask(item) ? 22 : (ordered ? 24 : 18),
                  child: _marker(item, ordered ? '${start + i}.' : '•'),
                ),
                Expanded(child: _itemBody(item, scaler)),
              ],
            ),
          ),
      ],
    );
  }

  static bool _isTask(md.Element item) => switch (item.children?.firstOrNull) {
    md.Element(tag: 'input') => true,
    _ => false,
  };

  Widget _marker(md.Element item, String text) {
    final checkbox = item.children?.firstOrNull;
    if (checkbox is md.Element && checkbox.tag == 'input') {
      final checked = checkbox.attributes['checked'] != null;
      // In the links' color, as tall as a capital and centred on the line.
      final accent = AppColors.accent;
      // Its own size, at the start of the marker's column (which is wider).
      final square = Container(
        width: 15,
        height: 15,
        margin: const EdgeInsets.only(top: 3.5),
        decoration: BoxDecoration(
          color: checked ? accent : null,
          border: Border.all(
            color: checked ? accent : accent.withValues(alpha: 0.7),
            width: 1.3,
          ),
          borderRadius: BorderRadius.circular(3.5),
        ),
        child: checked
            ? Icon(
                Codicons.check,
                size: 13,
                color: AppColors.conversationSurface,
              )
            : null,
      );
      final box = Align(
        alignment: AlignmentDirectional.topStart,
        widthFactor: 1,
        heightFactor: 1,
        child: square,
      );
      final toggle = options.onToggleTask;
      final task = int.tryParse(checkbox.attributes[_taskAttribute] ?? '');
      if (toggle == null || task == null) return box;
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => toggle(task),
          child: box,
        ),
      );
    }
    return Text(text, style: style.copyWith(color: AppColors.textMuted));
  }

  /// An item's text and blocks: a tight item's text is inline children, a
  /// loose one's is paragraphs.
  Widget _itemBody(md.Element item, TextScaler scaler) {
    final children = [
      for (final child in item.children ?? const <md.Node>[])
        if (!(child is md.Element && child.tag == 'input')) child,
    ];
    final inline = <md.Node>[];
    final blocks = <Widget>[];
    void flush() {
      if (inline.isEmpty) return;
      blocks.add(InlineCodeText(_inlines([...inline], style, options)));
      inline.clear();
    }

    for (final child in children) {
      final isBlock =
          child is md.Element &&
          const {
            'p',
            'ul',
            'ol',
            'pre',
            'blockquote',
            'table',
            'h1',
            'h2',
            'h3',
            'h4',
            'hr',
          }.contains(child.tag);
      if (!isBlock) {
        inline.add(child);
        continue;
      }
      flush();
      final block = _block(child, style, options, scaler);
      if (block != null) blocks.add(block);
    }
    flush();
    if (blocks.length == 1) return blocks.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, block) in blocks.indexed) ...[
          if (i > 0) const SizedBox(height: 4),
          block,
        ],
      ],
    );
  }
}

/// A table in a card as the steps' are, as wide as its columns up to the
/// width there is; wider, it scrolls sideways, with a bar to show it while
/// the pointer is over it or it scrolls.
class _Table extends StatefulWidget {
  const _Table({
    required this.node,
    required this.style,
    required this.options,
  });

  final md.Element node;
  final TextStyle style;
  final MarkdownOptions options;

  @override
  State<_Table> createState() => _TableState();
}

class _TableState extends State<_Table> with SidewaysWrap {
  /// Keeps the table's cells (and any selection in them) across wrap toggles.
  final _table = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final rows = <(bool, List<md.Element>)>[];
    for (final section in widget.node.children ?? const <md.Node>[]) {
      if (section is! md.Element) continue;
      for (final row in section.children ?? const <md.Node>[]) {
        if (row is! md.Element || row.tag != 'tr') continue;
        rows.add((
          section.tag == 'thead',
          [
            for (final cell in row.children ?? const <md.Node>[])
              if (cell is md.Element) cell,
          ],
        ));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows
        .map((row) => row.$2.length)
        .reduce((a, b) => a > b ? a : b);
    final line = BorderSide(color: themeColors['chat.requestBorder']);
    final wrap = effectiveWrapped;
    final table = Table(
      key: _table,
      // Wrapped, columns shrink to fit the available width so cells wrap,
      // capping each column's minimum width so long unbreakable tokens wrap
      // instead of clipping columns off the right edge.
      defaultColumnWidth: wrap
          ? _WrappedColumnWidth(columns)
          : const IntrinsicColumnWidth(),
      // The card draws the edge.
      border: TableBorder.symmetric(inside: line),
      children: [
        for (final (header, cells) in rows)
          TableRow(
            decoration: header
                ? BoxDecoration(color: AppColors.surfaceRaised)
                : null,
            children: [
              for (var i = 0; i < columns; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: i < cells.length
                      ? TableCellSelection(
                          child: InlineCodeText(
                            _inlines(
                              cells[i].children ?? const [],
                              header
                                  ? style.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                    )
                                  : style,
                              widget.options,
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
    Widget scroll(Widget table) => SingleChildScrollView(
      controller: wrapScroll,
      scrollDirection: Axis.horizontal,
      child: TableSelection(
        registrar: SelectionContainer.maybeOf(context),
        child: WillChangePaint(child: table),
      ),
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: wrapContextMenu(
        context,
        child: Container(
          // The edge over the cells, the header's color clipped to the
          // corners.
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.fromBorderSide(line),
          ),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
          clipBehavior: Clip.antiAlias,
          child: HoverScrollbar(
            controller: wrapScroll,
            // The table's selection is its own, not the scroll view's.
            child: SelectionContainer.disabled(
              child: wrap
                  // No wider than there is room for.
                  ? LayoutBuilder(
                      builder: (_, constraints) => scroll(
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: constraints.maxWidth,
                          ),
                          child: table,
                        ),
                      ),
                    )
                  : scroll(table),
            ),
          ),
        ),
      ),
    );
  }
}

/// Like [IntrinsicColumnWidth] with `flex: 1`, but caps each column's minimum
/// width at an equal share of the table's max width so long unbreakable tokens
/// (URLs, paths) wrap inside their cell instead of overflowing and clipping
/// columns off the right edge.
class _WrappedColumnWidth extends IntrinsicColumnWidth {
  const _WrappedColumnWidth(this.columns) : super(flex: 1);

  final int columns;

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    final min = super.minIntrinsicWidth(cells, containerWidth);
    return containerWidth.isFinite
        ? math.min(min, containerWidth / columns)
        : min;
  }
}

TextSpan _inlines(
  List<md.Node> nodes,
  TextStyle style,
  MarkdownOptions options,
) => TextSpan(
  style: style,
  children: [for (final node in nodes) _inline(node, style, options)],
);

Color get _markBackground =>
    themeColors.dark ? const Color(0x4DEAB308) : const Color(0x66FDE047);

InlineSpan _inline(md.Node node, TextStyle style, MarkdownOptions options) {
  if (node is md.Text) {
    // A comment is the writer's note, not shown (as HTML has it); the
    // parser joins it to the text after it.
    final text = node.text.contains('<!--')
        ? node.text.replaceAll(_htmlComment, '')
        : node.text;
    return TextSpan(text: _unescape(text));
  }
  if (node is! md.Element) return const TextSpan();
  final children = node.children ?? const <md.Node>[];
  List<InlineSpan> inner([TextStyle? next]) => [
    for (final child in children) _inline(child, next ?? style, options),
  ];
  if (node.tag == 'a') {
    final href = node.attributes['href'];
    if (options.fileTag?.call(href, _unescape(node.textContent))
        case final tag?) {
      return tag;
    }
  }
  return switch (node.tag) {
    'strong' || 'b' => TextSpan(
      style: TextStyle(
        fontWeight: FontWeight.w600,
        color: AppColors.textPrimary,
      ),
      children: inner(
        style.copyWith(
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
    ),
    'em' || 'i' => TextSpan(
      style: const TextStyle(fontStyle: FontStyle.italic),
      children: inner(style.copyWith(fontStyle: FontStyle.italic)),
    ),
    'del' || 's' || 'strike' => TextSpan(
      style: const TextStyle(decoration: TextDecoration.lineThrough),
      children: inner(style.copyWith(decoration: TextDecoration.lineThrough)),
    ),
    'u' || 'ins' => TextSpan(
      style: const TextStyle(decoration: TextDecoration.underline),
      children: inner(style.copyWith(decoration: TextDecoration.underline)),
    ),
    'mark' => InlineCodeSpan(
      background: _markBackground,
      horizontalPadding: 2,
      children: inner(),
    ),
    'kbd' => _kbdSpan(_unescape(node.textContent)),
    'sub' || 'sup' => _scriptSpan(
      children,
      style,
      options,
      superScript: node.tag == 'sup',
      footnote:
          node.tag == 'sup' &&
          (node.attributes['class'] == 'footnote-ref' ||
              node.attributes.containsKey('id')),
    ),
    'code' => switch (options.code?.call(_unescape(node.textContent))) {
      // A file's: as a tag naming it, its icon first.
      final recognizer? => () {
        final icon = options.codeIcon?.call(_unescape(node.textContent));
        final link = FileLink.parseText(_unescape(node.textContent));
        if (link != null && icon != null) {
          return _fileTagSpan(link: link, icon: icon, recognizer: recognizer);
        }
        return InlineCodeSpan(
          style: MarkdownView.codeStyle.copyWith(color: AppColors.accent),
          children: [
            if (icon != null)
              _linkIcon(
                icon,
                recognizer,
                const EdgeInsets.only(left: 3, right: 2),
              )
            else
              inlineCodePad,
            TextSpan(
              text: _unescape(node.textContent),
              recognizer: recognizer,
              mouseCursor: SystemMouseCursors.click,
            ),
            inlineCodePad,
          ],
        );
      }(),
      null => InlineCodeSpan(
        style: MarkdownView.codeStyle,
        children: [
          inlineCodePad,
          TextSpan(text: _unescape(node.textContent)),
          inlineCodePad,
        ],
      ),
    },
    'a' => switch ((options.link ?? _linkRecognizer)(node.attributes['href'])) {
      final recognizer? => () {
        final href = node.attributes['href'];
        final icon = options.linkIcon?.call(href);
        final link = FileLink.parseHref(href);
        if (link != null && icon != null) {
          return _fileTagSpan(link: link, icon: icon, recognizer: recognizer);
        }
        return TextSpan(
          style: TextStyle(color: AppColors.accent),
          children: [
            if (icon != null)
              _linkIcon(icon, recognizer, const EdgeInsets.only(right: 3)),
            for (final span in inner(style.copyWith(color: AppColors.accent)))
              _linked(span, recognizer),
          ],
        );
      }(),
      null => TextSpan(
        style: TextStyle(color: AppColors.accent),
        children: inner(style.copyWith(color: AppColors.accent)),
      ),
    },
    'math' => WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: MathView(
        node.textContent,
        display: node.attributes['display'] == 'block',
      ),
    ),
    'br' => const TextSpan(text: '\n'),
    'img' => switch (options.image) {
      final image? => WidgetSpan(
        child: image(
          _unescape(node.attributes['src'] ?? ''),
          _unescape(node.attributes['alt'] ?? ''),
          node.attributes['title'],
          width: double.tryParse(node.attributes['width'] ?? ''),
          height: double.tryParse(node.attributes['height'] ?? ''),
        ),
      ),
      null => TextSpan(text: '[${node.attributes['alt'] ?? 'image'}]'),
    },
    _ => TextSpan(children: inner()),
  };
}

WidgetSpan _kbdSpan(String label) => WidgetSpan(
  alignment: PlaceholderAlignment.middle,
  child: SelectableToken(
    text: label,
    child: ChatUnselectable(child: IdeKeycap(label)),
  ),
);

InlineSpan _scriptSpan(
  List<md.Node> children,
  TextStyle style,
  MarkdownOptions options, {
  required bool superScript,
  bool footnote = false,
}) {
  if (children.isEmpty) return const TextSpan();
  final baseSize = style.fontSize ?? MarkdownView.baseStyle.fontSize!;
  final scriptStyle = style.copyWith(
    fontSize: baseSize * 0.75,
    height: 1.0,
    color: footnote ? AppColors.accent : null,
  );
  final dy = superScript ? -baseSize * 0.35 : baseSize * 0.2;
  final plain = _unescape(children.map((c) => c.textContent).join());
  return WidgetSpan(
    alignment: PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
    child: Transform.translate(
      offset: Offset(0, dy),
      child: SelectableToken(
        text: plain,
        child: ChatUnselectable(
          child: InlineCodeText(_inlines(children, scriptStyle, options)),
        ),
      ),
    ),
  );
}

/// Opens [href] in the default browser (or mail app). Only web and mail
/// links: the text is the agent's, and `open` would as well run a local
/// file or app.
GestureRecognizer? _linkRecognizer(String? href) {
  final uri = href == null ? null : Uri.tryParse(href.trim());
  if (uri == null || !const {'http', 'https', 'mailto'}.contains(uri.scheme)) {
    return null;
  }
  return TapGestureRecognizer()..onTap = () => openExternal(uri.toString());
}

/// Whether [text] is HTML comments alone (`<!-- note -->`), which do not
/// show.
bool isHtmlComment(String text) => _htmlComments.hasMatch(text);

final _htmlComments = RegExp(r'^\s*(?:<!--[\s\S]*?-->\s*)+$');
final _htmlComment = RegExp(r'<!--[\s\S]*?-->');

const _fileIconSize = 14.0;

/// Whether a link to [written] (as the agent wrote it), [known] to be a
/// file or not (see [FileExistence.known]), goes to a folder: one written
/// with a slash after it, or a name without an extension that is not a
/// file found (`lib/ide`, not `LICENSE`).
bool _isFolder(String written, bool? known) {
  if (written.endsWith('/') || written.endsWith(r'\')) return true;
  if (known == true) return false;
  final name = written.split(RegExp(r'[/\\]')).last;
  // A leading dot is not an extension's (`.github`).
  return name.lastIndexOf('.') <= 0;
}

/// [icon] before a link: a tap on it goes where the link does.
WidgetSpan _linkIcon(
  Widget icon,
  GestureRecognizer recognizer,
  EdgeInsets padding,
) {
  icon = Padding(padding: padding, child: icon);
  if (recognizer is FileLinkRecognizer) {
    icon = FileLinkMenuRegion(menu: recognizer.menu, child: icon);
  }
  if (recognizer is TapGestureRecognizer) {
    icon = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: recognizer.onTap,
        child: icon,
      ),
    );
  }
  return WidgetSpan(alignment: PlaceholderAlignment.middle, child: icon);
}

/// [link] as a tag: the file's name only (not its folders), with the lines
/// it names after it (`app_theme.dart:129`), in the same chip as inline code.
InlineSpan _fileTagSpan({
  required FileLink link,
  required Widget icon,
  required GestureRecognizer recognizer,
}) {
  final range = link.range;
  final lines = range == null
      ? null
      : range.start == range.end
      ? ' L${range.start}'
      : ' L${range.start}-${range.end}';
  final color = AppColors.inlineCode;
  return InlineCodeSpan(
    style: MarkdownView.codeStyle.copyWith(color: color),
    children: [
      _linkIcon(icon, recognizer, const EdgeInsets.only(left: 3, right: 2)),
      TextSpan(
        text: hostBasename(link.path),
        recognizer: recognizer,
        mouseCursor: SystemMouseCursors.click,
      ),
      if (lines != null)
        TextSpan(
          text: lines,
          style: TextStyle(color: color.withValues(alpha: color.a * 0.72)),
          recognizer: recognizer,
          mouseCursor: SystemMouseCursors.click,
        ),
      inlineCodePad,
    ],
  );
}

/// [span] with every piece of its text tappable: a tap lands on the
/// innermost span, which does not inherit its parent's recognizer.
InlineSpan _linked(InlineSpan span, GestureRecognizer recognizer) =>
    switch (span) {
      // Code (or mark) in a link keeps its background, and goes where the link
      // does.
      InlineCodeSpan(
        :final text,
        :final style,
        :final children,
        :final background,
        :final horizontalPadding,
      ) =>
        InlineCodeSpan(
          text: text,
          style: style,
          background: background,
          horizontalPadding: horizontalPadding,
          recognizer: recognizer,
          mouseCursor: SystemMouseCursors.click,
          children: children == null
              ? null
              : [for (final child in children) _linked(child, recognizer)],
        ),
      // An image or token in a link (`[![alt](src)](href)`).
      WidgetSpan(:final child, :final alignment, :final baseline)
          when recognizer is TapGestureRecognizer =>
        WidgetSpan(
          alignment: alignment,
          baseline: baseline,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(onTap: recognizer.onTap, child: child),
          ),
        ),
      TextSpan(:final text, :final style, :final children) => TextSpan(
        text: text,
        style: style,
        recognizer: recognizer,
        mouseCursor: SystemMouseCursors.click,
        children: [
          for (final child in children ?? const <InlineSpan>[])
            _linked(child, recognizer),
        ],
      ),
      _ => span,
    };

String _unescape(String text) => text
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'");

/// Short-circuits reference-link and footnote lookup when the document defines
/// no link or footnote references, avoiding `markdown`'s `normalizeLinkLabel`
/// (`String.replaceRange` loop) on dense bracketed text while leaving inline
/// links (`[text](url)`) untouched.
bool _canSkipReferenceLink(md.InlineParser parser, {required bool isImage}) {
  final doc = parser.document;
  if (doc.linkReferences.isNotEmpty || doc.footnoteReferences.isNotEmpty) {
    return false;
  }
  if (isImage ? doc.imageLinkBuilder != null : doc.linkBuilder != null) {
    return false;
  }
  return parser.pos + 1 >= parser.source.length ||
      parser.charAt(parser.pos + 1) != 0x28 /* ( */;
}

class _FastLinkSyntax extends md.LinkSyntax {
  @override
  Iterable<md.Node>? close(
    md.InlineParser parser,
    covariant md.SimpleDelimiter opener,
    md.Delimiter? closer, {
    String? tag,
    required List<md.Node> Function() getChildren,
  }) {
    if (_canSkipReferenceLink(parser, isImage: false)) return null;
    return super.close(
      parser,
      opener,
      closer,
      tag: tag,
      getChildren: getChildren,
    );
  }
}

class _FastImageSyntax extends md.ImageSyntax {
  @override
  Iterable<md.Node>? close(
    md.InlineParser parser,
    covariant md.SimpleDelimiter opener,
    md.Delimiter? closer, {
    String? tag,
    required List<md.Node> Function() getChildren,
  }) {
    if (_canSkipReferenceLink(parser, isImage: true)) return null;
    return super.close(
      parser,
      opener,
      closer,
      tag: tag,
      getChildren: getChildren,
    );
  }
}

/// Scans a single-line `[label](dest)` or `![alt](dest)` starting at [pos]
/// (pointing at `[` or `!`) linearly without regex backtracking.
({String label, String destination, int end})? _scanSpacedBracketParen(
  String source,
  int pos, {
  required bool isImage,
}) {
  final len = source.length;
  final openBracket = isImage ? pos + 1 : pos;
  if (openBracket >= len || source.codeUnitAt(openBracket) != 0x5B /* [ */ ) {
    return null;
  }

  var i = openBracket + 1;
  while (i < len) {
    final c = source.codeUnitAt(i);
    if (c == 0x5D /* ] */ ) break;
    if (c == 0x0A /* \n */ ) return null;
    if (!isImage && c == 0x5B /* [ */ ) return null;
    if (isImage &&
        c == 0x21 /* ! */ &&
        i + 1 < len &&
        source.codeUnitAt(i + 1) == 0x5B /* [ */ ) {
      return null;
    }
    i++;
  }
  if (i >= len || source.codeUnitAt(i) != 0x5D /* ] */ ) return null;
  final closeBracket = i;
  if (!isImage && closeBracket == openBracket + 1) return null;

  final openParen = closeBracket + 1;
  if (openParen >= len || source.codeUnitAt(openParen) != 0x28 /* ( */ ) {
    return null;
  }

  var destStart = openParen + 1;
  if (destStart < len && source.codeUnitAt(destStart) == 0x3C /* < */ ) {
    destStart++;
  }
  var destEnd = destStart;
  var hasSpace = false;
  var closeParen = -1;
  for (var j = destStart; j < len; j++) {
    final c = source.codeUnitAt(j);
    if (c == 0x29 /* ) */ ) {
      destEnd = j;
      closeParen = j;
      break;
    }
    if (c == 0x3E /* > */ ) {
      if (j + 1 < len && source.codeUnitAt(j + 1) == 0x29 /* ) */ ) {
        destEnd = j;
        closeParen = j + 1;
        break;
      }
      return null;
    }
    if (c == 0x28 /* ( */ ||
        c == 0x3C /* < */ ||
        c == 0x22 /* " */ ||
        c == 0x0A /* \n */ ) {
      return null;
    }
    if (c == 0x20 /* space */ ) hasSpace = true;
  }
  if (closeParen < 0 || !hasSpace || destEnd <= destStart) return null;

  return (
    label: source.substring(openBracket + 1, closeBracket),
    destination: source.substring(destStart, destEnd),
    end: closeParen + 1,
  );
}

/// Parses local image syntax whose path contains spaces without valid
/// angle-bracket delimiters, such as
/// `![shot](/Users/me/Application Support/shot.png)` or an unclosed
/// `![shot](</Users/me/Application Support/shot.png)`: CommonMark rejects
/// unbracketed spaces and unmatched `<`, leaving raw text.
class _SpacedLocalImageSyntax extends md.InlineSyntax {
  _SpacedLocalImageSyntax() : super(r'!\[', startCharacter: 0x21 /* ! */);

  static final _imagePath = RegExp(
    r'^(?:/(?!/)|[A-Za-z]:[/\\]|~[/\\]|file://).*\.(?:png|jpe?g|gif|webp|bmp|svg)$',
    caseSensitive: false,
  );

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (pos >= parser.source.length || parser.source.codeUnitAt(pos) != 0x21) {
      return false;
    }
    final scanned = _scanSpacedBracketParen(parser.source, pos, isImage: true);
    if (scanned == null) return false;
    final src = scanned.destination.trim();
    if (src.isEmpty || !src.contains(' ') || !_imagePath.hasMatch(src)) {
      return false;
    }
    parser.writeText();
    final element = md.Element.empty('img')
      ..attributes['src'] = src
      ..attributes['alt'] = scanned.label;
    parser.addNode(element);
    parser.consume(scanned.end - pos);
    return true;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) => false;
}

/// Parses markdown links whose local/file path contains spaces without valid
/// angle-bracket delimiters, such as
/// `[plan.json](/Users/me/Application Support/.../plan.json)` or an unclosed
/// `[hero.webp](</Users/me/Application Support/.../hero.webp)`: CommonMark
/// rejects unescaped spaces in bare destinations and unmatched `<`.
class _SpacedLocalLinkSyntax extends md.InlineSyntax {
  _SpacedLocalLinkSyntax() : super(r'\[', startCharacter: 0x5B /* [ */);

  /// A trailing single-quoted markdown link title (` 'title'`), which belongs
  /// to standard CommonMark links rather than a spaced path.
  static final _singleQuotedTitle = RegExp(r"\s+'[^']*'$");

  /// Must look like a file/folder path: absolute (`/`, `C:/`, `~/`), file/SSH
  /// scheme (`file://`, `local:`, `ssh://`), or a relative path with a slash.
  static final _pathLikeDestination = RegExp(
    r'^(?:/(?!/)|[A-Za-z]:[/\\]|~[/\\]|file://|local:|ssh://[^/\s]+/|[^/\s][^:]*[/\\])',
    caseSensitive: false,
  );

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (pos >= parser.source.length || parser.source.codeUnitAt(pos) != 0x5B) {
      return false;
    }
    // Do not steal an image (`![alt](...)`) that `_SpacedLocalImageSyntax` declined.
    if (pos > 0 && parser.source.codeUnitAt(pos - 1) == 0x21) return false;
    final scanned = _scanSpacedBracketParen(parser.source, pos, isImage: false);
    if (scanned == null) return false;
    final label = scanned.label;
    final href = scanned.destination.trim();
    if (label.isEmpty || href.isEmpty || !href.contains(' ')) return false;
    if (_singleQuotedTitle.hasMatch(href)) return false;
    if (!_pathLikeDestination.hasMatch(href)) return false;
    if (FileLink.parseHref(href) == null) return false;
    parser.writeText();
    final children = md.InlineParser(label, parser.document).parse();
    parser.addNode(md.Element('a', children)..attributes['href'] = href);
    parser.consume(scanned.end - pos);
    return true;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) => false;
}

/// Raw inner markdown (with the outer `>` markers stripped) for each
/// `blockquote` element parsed by [_SourceBlockquoteSyntax]. Stored out of
/// band so `element.attributes` (and `md.renderToHtml`) stay untouched.
final _blockquoteSource = Expando<String>('blockquoteSource');

/// Records each blockquote's inner markdown lines as [md.BlockquoteSyntax]
/// parses them, supporting nested blockquotes via a parse stack.
class _SourceBlockquoteSyntax extends md.BlockquoteSyntax {
  const _SourceBlockquoteSyntax();

  static final List<List<md.Line>?> _captured = [];

  @override
  List<md.Line> parseChildLines(md.BlockParser parser) {
    final lines = super.parseChildLines(parser);
    if (_captured.isNotEmpty) {
      _captured[_captured.length - 1] = lines;
    }
    return lines;
  }

  @override
  md.Node parse(md.BlockParser parser) {
    _captured.add(null);
    final md.Node node;
    final List<md.Line>? lines;
    try {
      node = super.parse(parser);
    } finally {
      lines = _captured.removeLast();
    }
    if (node is md.Element && lines != null) {
      _blockquoteSource[node] = _quoteSource(lines);
    }
    return node;
  }

  static String _quoteSource(List<md.Line> lines) {
    var start = 0;
    var end = lines.length;
    while (start < end && lines[start].isBlankLine) {
      start++;
    }
    while (end > start && lines[end - 1].isBlankLine) {
      end--;
    }
    return [for (var i = start; i < end; i++) lines[i].content].join('\n');
  }
}
