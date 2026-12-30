import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show Uint8List, compute;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image/image.dart' as img;

import '../../icons/brand_logos.dart';
import '../../l10n/l10n.dart';
import '../../platform/app_platform.dart';
import '../../theme/app_theme.dart';
import '../../theme/workbench_theme.dart' show themeColors;
import '../../workspace/window_controls.dart';
import '../chat_column.dart';
import '../chat_models.dart';
import '../composer/composer_embeds.dart' show ComposerVocabulary;
import '../selection/chat_selection.dart'
    show ChatSelectionPart, MarkdownBlockSpan, SelectedItemBlocks;
import '../session_links.dart' show SessionLinks;
import '../side_panel/file_open.dart';
import '../step_folds.dart' show StepFold, StepRow, StepTally;
import 'agent_message_block.dart' show ChatKernelScope;
import 'chat_item_view.dart' show ChatItemView, isStep;
import 'code_citation.dart';
import 'content_image.dart';
import 'fold_line.dart'
    show FoldSummary, FoldWebIcon, StepsFoldLine, TurnEdits, WorkFoldLine;
import 'markdown_view.dart';
import 'mermaid_code_block.dart';

/// settings.json's `chat.replyImageBranding`: whether images copied from a
/// reply show the BaoCode mark in the bottom-right corner, as Settings →
/// Appearance turns it on or off. Unset: on.
abstract final class ReplyImageBranding {
  static const settingKey = 'chat.replyImageBranding';

  /// Whether copied reply images include the BaoCode mark; main() keeps it to
  /// settings.json ([follow]).
  static final ValueNotifier<bool> shown = ValueNotifier(true);

  /// [value] as settings.json has it.
  static bool parse(Object? value) => value != false;

  /// [on] as settings.json keeps it; null (not written) for on.
  static Object? setting(bool on) => on ? null : false;

  /// Sets [shown] from [read] now and whenever [changes] notifies.
  static void follow(Listenable changes, Object? Function() read) {
    void update() => shown.value = parse(read());
    update();
    changes.addListener(update);
  }
}

/// Content width bounds (logical pixels) for rendered reply images: faithful
/// to the live chat column while staying readable from narrow split panes or
/// ultrawide full-width windows.
const _minContentWidth = 520.0;
const _maxContentWidth = 1040.0;
const _fallbackContentWidth = 720.0;

const _horizontalPadding = 28.0;
const _topPadding = 24.0;
const _bottomPadding = 24.0;
const _bottomPaddingWithBranding = 18.0;

const _targetPixelRatio = 2.0;

// The GPU limits apply to each snapshot, not the whole PNG.
const _maxTextureDimension = 8192;
const _maxTexturePixels = 16 * 1024 * 1024;

// Keep the previously supported reply length. Bound the assembled RGBA image
// to 128 MiB, or 64 MiB for Windows' CF_DIBV5 (clipboard_images.cpp).
const _maxReplyHeight = 32768;
const _maxImagePixels = 32 * 1024 * 1024;
const _windowsMaxImagePixels = 16 * 1024 * 1024;

/// Upper bound on waiting for async markdown children (syntax highlighting,
/// Mermaid diagrams, SVG icons) before snapshotting.
const _settleTimeout = Duration(seconds: 3);

/// Cheap pre-flight volume ceilings enforced before prewarming images or
/// constructing the offscreen widget tree (protects against Select-All over
/// huge multi-hundred-turn histories).
@visibleForTesting
const replyImageMaxBlocks = 200;
@visibleForTesting
const replyImageMaxChars = 200000;
@visibleForTesting
const replyImageMaxPrewarmImages = 32;

const _maxPrewarmConcurrency = 4;

/// Override for clipboard image writing in tests.
@visibleForTesting
Future<bool> Function(ImageAttachment image)? debugWriteReplyImage;

/// Writes a rendered [image] to the system clipboard (or [debugWriteReplyImage]
/// in tests).
Future<bool> writeReplyImageToClipboard(ImageAttachment image) {
  final writer = debugWriteReplyImage ?? WindowControls.writePasteboardImage;
  return writer(image);
}

/// Reads the live conversation column width from the nearest ancestor
/// [RenderChatColumn], clamped to readable bounds.
double replyImageColumnWidth(BuildContext context) {
  var node = context.findRenderObject();
  while (node != null) {
    if (node is RenderChatColumn) {
      if (node.columnWidth case final width? when width > 0) {
        return width.clamp(_minContentWidth, _maxContentWidth);
      }
      break;
    }
    node = node.parent;
  }
  return _fallbackContentWidth;
}

/// Keep [target] even across multiple textures. Only scale down to fit the
/// final clipboard bitmap, accounting for both dimensions rounding up.
@visibleForTesting
double? replyImagePixelRatio(Size size, {double target = _targetPixelRatio}) {
  if (size.isEmpty) return target;
  if (size.height > _maxReplyHeight) return null;
  final maxPixels = AppPlatform.isWindows
      ? _windowsMaxImagePixels
      : _maxImagePixels;
  bool fits(double ratio) {
    final width = (size.width * ratio).ceil();
    final height = (size.height * ratio).ceil();
    return width <= _maxTextureDimension &&
        height <= _maxReplyHeight &&
        width * height <= maxPixels;
  }

  if (fits(target)) return target;
  // Find the largest safe scale to within one output pixel. The area alone
  // would miss rounding at the Windows clipboard's hard byte limit.
  var low = 0.0;
  var high = target;
  while ((high - low) * size.longestSide > 1) {
    final mid = (low + high) / 2;
    if (fits(mid)) {
      low = mid;
    } else {
      high = mid;
    }
  }
  return low >= 0.5 ? low : null;
}

/// A single block-aligned visual slice to render in an exported image.
sealed class ReplyImageBlock {
  const ReplyImageBlock();
}

/// A folded turn work summary line (`Worked for 2m 32s · ...`).
final class WorkFoldImageBlock extends ReplyImageBlock {
  const WorkFoldImageBlock({
    required this.worked,
    required this.edits,
    this.tally,
    this.images = const [],
    this.imageFiles = const [],
    this.webIcons = const [],
    this.stopped = false,
    this.expanded = false,
  });

  final Duration worked;
  final TurnEdits edits;
  final StepTally? tally;
  final List<ChatImage> images;
  final List<String> imageFiles;
  final List<FoldWebIcon> webIcons;
  final bool stopped;
  final bool expanded;
}

/// A folded quick-step run summary line (`Read 3 files, ran 2 commands`).
final class StepsFoldImageBlock extends ReplyImageBlock {
  const StepsFoldImageBlock({
    required this.tally,
    this.images = const [],
    this.imageFiles = const [],
    this.webIcons = const [],
    this.expanded = false,
  });

  final StepTally tally;
  final List<ChatImage> images;
  final List<String> imageFiles;
  final List<FoldWebIcon> webIcons;
  final bool expanded;
}

/// A full or top-level-block-sliced assistant markdown reply.
final class AssistantMarkdownImageBlock extends ReplyImageBlock {
  const AssistantMarkdownImageBlock(this.markdown, {this.blockRange});

  final String markdown;

  /// Inclusive top-level markdown block slice (`start..end`), or null for the
  /// entire reply.
  final ({int start, int end})? blockRange;
}

/// A chat item rendered whole (e.g. [UserMessageItem], [ThinkingItem],
/// [ToolCallItem], [TerminalItem], [CodeDiffItem], [AgentItem], [PlanItem],
/// [NoticeItem], [KernelSwitchItem]).
final class ChatItemImageBlock extends ReplyImageBlock {
  const ChatItemImageBlock(
    this.item, {
    this.expanded = false,
    this.historicalTodo = false,
    this.liveTodo = false,
  });

  final ChatItem item;
  final bool expanded;
  final bool historicalTodo;
  final bool liveTodo;
}

/// Resolves [selected] item/block hits from [ChatSelectionController] into
/// ordered, whole-block [ReplyImageBlock] entries matching what is currently
/// visible in the conversation (never cropping inside a paragraph, list, code
/// block, table, Mermaid diagram, fold line, or user message bubble).
List<ReplyImageBlock> resolveSelectionImageBlocks({
  required List<SelectedItemBlocks> selected,
  required int itemCount,
  required ChatItem Function(int index) itemAt,
  required StepRow Function(int index) rowAt,
  required bool Function(int index) isExpanded,
  required bool Function(StepFold fold) isFoldOpen,
  required FoldSummary Function(StepFold fold) summaryOf,
  bool Function(int index)? isHistoricalTodo,
  bool Function(int index)? isLiveTodo,
}) {
  final blocks = <ReplyImageBlock>[];
  for (final entry in selected) {
    final index = entry.index;
    if (index < 0 || index >= itemCount) continue;
    final row = rowAt(index);
    final item = itemAt(index);
    final hasWorkLine = row.work?.worked != null;
    final hasStepsLine = row.steps != null;
    final hasItem = row.item;
    if (!hasWorkLine && !hasStepsLine && !hasItem) continue;

    bool includeWork;
    bool includeSteps;
    bool includeItem;
    ({int start, int end})? mdRange;

    if (entry.whole) {
      includeWork = hasWorkLine;
      includeSteps = hasStepsLine;
      includeItem = hasItem;
    } else {
      includeWork =
          hasWorkLine && entry.blocks.contains(ChatSelectionPart.workFold);
      includeSteps =
          hasStepsLine && entry.blocks.contains(ChatSelectionPart.stepsFold);
      int? minMd;
      int? maxMd;
      for (final tag in entry.blocks) {
        if (tag is MarkdownBlockSpan) {
          minMd = minMd == null ? tag.start : math.min(minMd, tag.start);
          maxMd = maxMd == null ? tag.end : math.max(maxMd, tag.end);
        }
      }
      if (minMd != null && maxMd != null) {
        mdRange = (start: minMd, end: maxMd);
        includeItem = hasItem;
      } else {
        includeItem =
            hasItem && entry.blocks.contains(ChatSelectionPart.itemBody);
      }
      // Fallback: if a selected endpoint hit text outside any tagged region,
      // include all visible parts of that row rather than silently dropping it.
      if (!includeWork && !includeSteps && !includeItem) {
        includeWork = hasWorkLine;
        includeSteps = hasStepsLine;
        includeItem = hasItem;
      }
    }

    if (includeWork) {
      final fold = row.work!;
      final summary = summaryOf(fold);
      blocks.add(
        WorkFoldImageBlock(
          worked: fold.worked!,
          stopped: fold.stopped,
          edits: summary.edits,
          tally: summary.tally,
          images: summary.images,
          imageFiles: summary.imageFiles,
          webIcons: summary.webIcons,
          expanded: isFoldOpen(fold),
        ),
      );
    }
    if (includeSteps) {
      final fold = row.steps!;
      final summary = summaryOf(fold);
      blocks.add(
        StepsFoldImageBlock(
          tally: summary.tally,
          images: summary.images,
          imageFiles: summary.imageFiles,
          webIcons: summary.webIcons,
          expanded: isFoldOpen(fold),
        ),
      );
    }
    if (includeItem) {
      if (item is AssistantTextItem) {
        if (item.text.trim().isNotEmpty) {
          blocks.add(
            AssistantMarkdownImageBlock(item.text, blockRange: mdRange),
          );
        }
      } else if (item is LiveStatusItem && !item.visible) {
        // Hidden status row: nothing visible to render.
      } else {
        blocks.add(
          ChatItemImageBlock(
            item,
            expanded: isExpanded(index),
            historicalTodo: isHistoricalTodo?.call(index) ?? false,
            liveTodo: isLiveTodo?.call(index) ?? false,
          ),
        );
      }
    }
  }
  return blocks;
}

/// Renders [markdown] offscreen into a PNG matching the live conversation
/// window's exact theme, typography, syntax highlighting, file icons, tables,
/// math, Mermaid diagrams, and local images, then copies it to the clipboard.
Future<bool> copyMarkdownReplyAsImage(
  BuildContext context,
  String markdown, {
  double? contentWidth,
  bool? branding,
}) async {
  final image = await renderMarkdownReplyImage(
    context,
    markdown,
    contentWidth: contentWidth,
    branding: branding,
  );
  if (image == null) return false;
  return writeReplyImageToClipboard(image);
}

/// Renders [blocks] (whole-block conversation slices, including assistant
/// markdown block ranges, user message bubbles, and fold summary rows)
/// offscreen into a PNG and copies it to the clipboard.
Future<bool> copySelectionBlocksAsImage(
  BuildContext context,
  List<ReplyImageBlock> blocks, {
  double? contentWidth,
  bool? branding,
}) async {
  final image = await renderSelectionBlocksImage(
    context,
    blocks,
    contentWidth: contentWidth,
    branding: branding,
  );
  if (image == null) return false;
  return writeReplyImageToClipboard(image);
}

/// Fast synchronous pre-flight volume check that rejects oversized selections
/// (e.g. Select All on a massive history) before decoding images or building
/// the offscreen render tree.
@visibleForTesting
bool exceedsSelectionImageLimits(
  List<ReplyImageBlock> blocks, {
  FileOpenScope? files,
}) {
  if (blocks.length > replyImageMaxBlocks) return true;
  var totalChars = 0;
  var totalImages = 0;

  for (final block in blocks) {
    switch (block) {
      case AssistantMarkdownImageBlock(:final markdown, :final blockRange):
        if (blockRange == null) {
          totalChars += markdown.length;
        } else if (markdown.length <= replyImageMaxChars - totalChars) {
          totalChars += markdown.length;
        } else {
          // A small block slice from a huge assistant reply: measure only the
          // sliced top-level blocks before tripping the char ceiling.
          totalChars += MarkdownView.slicedTextLength(markdown, blockRange);
        }
        if (totalChars > replyImageMaxChars) return true;
        if (files != null &&
            (markdown.contains('![') || markdown.contains('<img'))) {
          for (final src in MarkdownView.imageSourcesInRange(
            markdown,
            blockRange: blockRange,
          )) {
            if (markdownImagePath(src, files) != null) {
              totalImages++;
              if (totalImages > replyImageMaxPrewarmImages) return true;
            }
          }
        }
      case WorkFoldImageBlock(
        :final images,
        :final imageFiles,
        :final expanded,
      ):
        totalChars += 128;
        if (totalChars > replyImageMaxChars) return true;
        if (!expanded) {
          final count = images.isNotEmpty
              ? math.min(4, images.length)
              : (files == null
                    ? 0
                    : math.min(
                        4,
                        toolImageFilePaths(imageFiles, files).length,
                      ));
          totalImages += count;
          if (totalImages > replyImageMaxPrewarmImages) return true;
        }
      case StepsFoldImageBlock(
        :final images,
        :final imageFiles,
        :final expanded,
      ):
        totalChars += 128;
        if (totalChars > replyImageMaxChars) return true;
        if (!expanded) {
          final count = images.isNotEmpty
              ? math.min(4, images.length)
              : (files == null
                    ? 0
                    : math.min(
                        4,
                        toolImageFilePaths(imageFiles, files).length,
                      ));
          totalImages += count;
          if (totalImages > replyImageMaxPrewarmImages) return true;
        }
      case ChatItemImageBlock(:final item, :final expanded):
        totalChars += _estimateItemChars(item, expanded: expanded);
        if (totalChars > replyImageMaxChars) return true;
        totalImages += _estimateItemImages(
          item,
          expanded: expanded,
          files: files,
        );
        if (totalImages > replyImageMaxPrewarmImages) return true;
    }
  }
  return false;
}

int _estimateItemChars(ChatItem item, {required bool expanded}) =>
    switch (item) {
      UserMessageItem(:final text) => text.length,
      AssistantTextItem(:final text) => text.length,
      ThinkingItem(:final text) => expanded ? text.length : 64,
      ToolCallItem(:final target, :final output, :final results) =>
        target.length +
            (expanded
                ? (output?.length ?? 0) +
                      results.fold<int>(0, (sum, r) => sum + r.length)
                : 0),
      TerminalItem(:final command, :final output) =>
        command.length + (expanded ? output.length : 0),
      CodeDiffItem(:final lines) =>
        expanded ? lines.fold<int>(0, (sum, l) => sum + l.text.length + 8) : 64,
      PlanItem(:final title, :final text) =>
        (title?.length ?? 0) + (text?.length ?? 0),
      NoticeItem(:final text) => text.length,
      AgentItem(:final description) => description.length,
      KernelSwitchItem() || LiveStatusItem() => 64,
    };

int _estimateItemImages(
  ChatItem item, {
  required bool expanded,
  required FileOpenScope? files,
}) => switch (item) {
  UserMessageItem(fromAgent: null, :final images) => images.length,
  final ToolCallItem tool when tool.status != ToolStatus.failed => () {
    final inline = toolImages(tool).length;
    final rawCount = inline > 0
        ? inline
        : (files == null
              ? 0
              : toolImageFilePaths(
                  imageFilesOf(tool.kind, tool.path, tool.imageFiles),
                  files,
                ).length);
    if (tool.kind == ToolKind.image || expanded) return rawCount;
    return math.min(1, rawCount);
  }(),
  _ => 0,
};

/// Renders [markdown] offscreen into a PNG [ImageAttachment] using the styling
/// and scopes currently active at [context].
///
/// Rendering happens purely on-demand in a detached [BuildOwner] and
/// [PipelineOwner], so normal chat scrolling and streaming pay zero
/// [RepaintBoundary] or offscreen cost.
Future<ImageAttachment?> renderMarkdownReplyImage(
  BuildContext context,
  String markdown, {
  double? contentWidth,
  bool? branding,
  double? pixelRatio,
}) async {
  if (markdown.trim().isEmpty) return null;
  return renderSelectionBlocksImage(
    context,
    [AssistantMarkdownImageBlock(markdown)],
    contentWidth: contentWidth,
    branding: branding,
    pixelRatio: pixelRatio,
  );
}

/// Renders ordered whole-block [blocks] offscreen into a PNG [ImageAttachment]
/// using the exact theme, typography, scopes, tiling, and branding settings
/// active at [context], with zero selection highlights or interactive hover
/// controls.
Future<ImageAttachment?> renderSelectionBlocksImage(
  BuildContext context,
  List<ReplyImageBlock> blocks, {
  double? contentWidth,
  bool? branding,
  double? pixelRatio,
}) async {
  final effective = [
    for (final block in blocks)
      if (block is! AssistantMarkdownImageBlock ||
          block.markdown.trim().isNotEmpty)
        block,
  ];
  if (effective.isEmpty) return null;

  // Capture all inherited context synchronously before any await so the live
  // BuildContext is never touched after an async gap.
  final theme = Theme.of(context);
  final defaultTextStyle = DefaultTextStyle.of(context).style;
  final mediaQuery = MediaQuery.of(context);
  final textDirection = Directionality.of(context);
  final locale = Localizations.maybeLocaleOf(context) ?? const Locale('en');
  final assetBundle = DefaultAssetBundle.of(context);
  final codeScope = context.getInheritedWidgetOfExactType<CodeCitationScope>();
  final fileScope = FileOpenScope.find(context);
  if (exceedsSelectionImageLimits(effective, files: fileScope)) return null;
  final vocabulary = context
      .getInheritedWidgetOfExactType<ComposerVocabulary>();
  final kernelScope = context.getInheritedWidgetOfExactType<ChatKernelScope>();
  final sessionLinks = context.getInheritedWidgetOfExactType<SessionLinks>();
  final background = themeColors['editor.background'].withValues(alpha: 1.0);
  final showBranding = branding ?? ReplyImageBranding.shown.value;
  final targetRatio = pixelRatio ?? _targetPixelRatio;
  final innerWidth = (contentWidth ?? replyImageColumnWidth(context)).clamp(
    _minContentWidth,
    _maxContentWidth,
  );
  final totalWidth = innerWidth + 2 * _horizontalPadding;

  // Pre-warm async assets before building the detached tree so they paint
  // synchronously on the first pass without placeholders or shimmers.
  await Future.wait([
    if (showBranding) _prewarmAssetSvg(BaoCodeLogo.asset, assetBundle),
    _prewarmBlockAssets(effective, fileScope, devicePixelRatio: targetRatio),
  ]);

  // Track in-flight TextMate syntax highlighting futures so code blocks are
  // always colored before snapshotting.
  var pendingAsync = 0;
  Completer<void>? asyncTick;
  void notifyAsync() {
    final tick = asyncTick;
    asyncTick = null;
    if (tick != null && !tick.isCompleted) tick.complete();
  }

  Future<T> track<T>(Future<T> future) {
    pendingAsync++;
    return future.whenComplete(() {
      pendingAsync--;
      notifyAsync();
    });
  }

  final wrappedCodeScope = codeScope == null
      ? null
      : (Widget child) => CodeCitationScope(
          root: codeScope.root,
          onOpen: codeScope.onOpen,
          colorize: codeScope.colorize == null
              ? null
              : (path, code) => track(codeScope.colorize!(path, code)),
          colorizeBlock: codeScope.colorizeBlock == null
              ? null
              : (language, code) =>
                    track(codeScope.colorizeBlock!(language, code)),
          syntax: codeScope.syntax,
          child: child,
        );

  final wrappedFileScope = fileScope == null
      ? null
      : (Widget child) => FileOpenScope(
          root: fileScope.root,
          paths: fileScope.paths,
          onOpen: fileScope.onOpen,
          existence: fileScope.existence,
          folders: fileScope.folders,
          readBytes: fileScope.readBytes,
          sizeOf: fileScope.sizeOf,
          fileStamp: fileScope.fileStamp,
          inPanel: fileScope.inPanel,
          onOpenInIde: fileScope.onOpenInIde,
          onOpenFolder: fileScope.onOpenFolder,
          roots: fileScope.roots,
          shownRoots: fileScope.shownRoots,
          seen: fileScope.seen,
          home: fileScope.home,
          local: fileScope.local,
          host: fileScope.host,
          existsHere: fileScope.existsHere,
          openOnHost: fileScope.openOnHost,
          child: child,
        );

  final children = <Widget>[];
  for (var i = 0; i < effective.length; i++) {
    final block = effective[i];
    if (i > 0) {
      final gap = _gapBetweenImageBlocks(effective[i - 1], block);
      if (gap > 0) children.add(SizedBox(height: gap));
    }
    children.add(_buildImageBlock(block));
  }

  Widget content = ColoredBox(
    color: background,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        _horizontalPadding,
        _topPadding,
        _horizontalPadding,
        showBranding ? _bottomPaddingWithBranding : _bottomPadding,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...children,
          if (showBranding) ...[
            const SizedBox(height: 16),
            const _ReplyBrandingMark(),
          ],
        ],
      ),
    ),
  );

  if (wrappedCodeScope != null) content = wrappedCodeScope(content);
  if (wrappedFileScope != null) content = wrappedFileScope(content);
  if (vocabulary != null) {
    content = ComposerVocabulary(
      commands: vocabulary.commands,
      members: vocabulary.members,
      stashes: vocabulary.stashes,
      stash: vocabulary.stash,
      suggestFiles: vocabulary.suggestFiles,
      sessions: vocabulary.sessions,
      child: content,
    );
  }
  if (kernelScope != null) {
    content = ChatKernelScope(
      kernelId: kernelScope.kernelId,
      peerKernels: kernelScope.peerKernels,
      modelBadge: kernelScope.modelBadge,
      peerModels: kernelScope.peerModels,
      child: content,
    );
  }
  if (sessionLinks != null) {
    content = SessionLinks(host: sessionLinks.host, child: content);
  }

  final hasNonMarkdownBlock = effective.any(
    (block) => block is! AssistantMarkdownImageBlock,
  );

  final tree = TickerMode(
    enabled: false,
    child: DefaultAssetBundle(
      bundle: assetBundle,
      child: Directionality(
        textDirection: textDirection,
        child: MediaQuery(
          data: mediaQuery.copyWith(
            devicePixelRatio: targetRatio,
            padding: EdgeInsets.zero,
            viewPadding: EdgeInsets.zero,
            viewInsets: EdgeInsets.zero,
          ),
          child: Localizations(
            locale: locale,
            delegates: AppLocalizations.localizationsDelegates,
            child: Theme(
              data: theme,
              child: DefaultTextStyle(
                style: defaultTextStyle,
                child: MarkdownSnapshotScope(child: content),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  final boundary = RenderRepaintBoundary();
  final root = _OffscreenRoot(totalWidth, boundary);
  var dirty = false;
  Completer<void>? dirtyTick;
  void markDirty() {
    dirty = true;
    final tick = dirtyTick;
    dirtyTick = null;
    if (tick != null && !tick.isCompleted) tick.complete();
  }

  final pipelineOwner = PipelineOwner(onNeedVisualUpdate: markDirty);
  final focusManager = FocusManager();
  final buildOwner = BuildOwner(
    focusManager: focusManager,
    onBuildScheduled: markDirty,
  );
  pipelineOwner.rootNode = root;
  root.prepareInitialFrame();

  final rootElement = RenderObjectToWidgetAdapter<RenderBox>(
    container: boundary,
    child: tree,
  ).attachToRenderTree(buildOwner);

  void pump() {
    dirty = false;
    buildOwner.buildScope(rootElement);
    buildOwner.finalizeTree();
    pipelineOwner.flushLayout();
    pipelineOwner.flushCompositingBits();
    pipelineOwner.flushPaint();
  }

  try {
    pump();

    // Let microtasks (e.g. cached SVG loads) settle immediately.
    await Future<void>.microtask(() {});
    if (dirty) pump();

    // Wait for async syntax highlighting, Mermaid layout queue, or uncached
    // SVG/image loads without blocking the UI thread or hanging indefinitely.
    final deadline = DateTime.now().add(_settleTimeout);
    var passes = 0;
    while (passes < 64 && DateTime.now().isBefore(deadline)) {
      passes++;
      if (dirty) {
        pump();
        continue;
      }
      if (MermaidCodeBlock.hasPendingRenders) {
        MermaidCodeBlock.drainNextRender();
        if (dirty) pump();
        await Future<void>.delayed(Duration.zero);
        continue;
      }
      if (pendingAsync > 0) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) break;
        asyncTick ??= Completer<void>();
        dirtyTick ??= Completer<void>();
        await _waitOrTimeout([asyncTick!.future, dirtyTick!.future], remaining);
        if (dirty) pump();
        continue;
      }
      // Give one short event-loop turn for uncached SVG file/brand icons (if
      // any) on the first idle check; exit right away once quiescent.
      if (passes == 1 && (fileScope != null || hasNonMarkdownBlock)) {
        dirtyTick ??= Completer<void>();
        await _waitOrTimeout([
          dirtyTick!.future,
        ], const Duration(milliseconds: 16));
        if (dirty) {
          pump();
          continue;
        }
      }
      break;
    }

    if (dirty || boundary.debugNeedsLayout || boundary.debugNeedsPaint) {
      pump();
    }

    final size = boundary.size;
    if (size.isEmpty) return null;

    final ratio = replyImagePixelRatio(size, target: targetRatio);
    if (ratio == null) return null;
    final bytes = await root.toPng(ratio);
    if (bytes == null) return null;
    return ImageAttachment(
      bytes: bytes,
      mediaType: 'image/png',
      name: 'reply.png',
    );
  } finally {
    buildOwner.buildScope(rootElement, () {
      rootElement.update(
        RenderObjectToWidgetAdapter<RenderBox>(container: boundary),
      );
    });
    buildOwner.finalizeTree();
    pipelineOwner.rootNode = null;
    root.child = null;
    boundary.dispose();
    root.dispose();
    pipelineOwner.dispose();
    focusManager.dispose();
  }
}

Widget _buildImageBlock(ReplyImageBlock block) => switch (block) {
  WorkFoldImageBlock(
    :final worked,
    :final edits,
    :final tally,
    :final images,
    :final imageFiles,
    :final webIcons,
    :final stopped,
    :final expanded,
  ) =>
    WorkFoldLine(
      worked: worked,
      stopped: stopped,
      tally: tally,
      edits: edits,
      images: images,
      imageFiles: imageFiles,
      webIcons: webIcons,
      expanded: expanded,
      onToggle: () {},
    ),
  StepsFoldImageBlock(
    :final tally,
    :final images,
    :final imageFiles,
    :final webIcons,
    :final expanded,
  ) =>
    StepsFoldLine(
      tally: tally,
      images: images,
      imageFiles: imageFiles,
      webIcons: webIcons,
      expanded: expanded,
      onToggle: () {},
    ),
  AssistantMarkdownImageBlock(:final markdown, :final blockRange) =>
    MarkdownView(markdown, blockRange: blockRange),
  ChatItemImageBlock(
    :final item,
    :final expanded,
    :final historicalTodo,
    :final liveTodo,
  ) =>
    ChatItemView(
      item: item,
      expanded: expanded,
      historicalTodo: historicalTodo,
      liveTodo: liveTodo,
    ),
};

bool _isHumanPromptBlock(ReplyImageBlock block) => switch (block) {
  ChatItemImageBlock(item: UserMessageItem(fromAgent: null)) => true,
  _ => false,
};

bool _isStepImageBlock(ReplyImageBlock block) => switch (block) {
  WorkFoldImageBlock() || StepsFoldImageBlock() => true,
  ChatItemImageBlock(:final item) =>
    isStep(item) || (item is UserMessageItem && item.fromAgent != null),
  AssistantMarkdownImageBlock() => false,
};

double _gapBetweenImageBlocks(ReplyImageBlock previous, ReplyImageBlock next) {
  if (_isHumanPromptBlock(next)) {
    return previous is ChatItemImageBlock && previous.item is KernelSwitchItem
        ? 16
        : 22;
  }
  if (next is ChatItemImageBlock && next.item is KernelSwitchItem) return 20;
  if (_isHumanPromptBlock(previous)) return 14;
  if (_isStepImageBlock(previous) && _isStepImageBlock(next)) return 0;
  return 10;
}

ImageProvider _contentImageProvider(Uint8List bytes, double devicePixelRatio) {
  final maxDecodedWidth = contentImageMaxWidth * devicePixelRatio;
  final size = imagePixelSize(bytes);
  final cacheWidth = switch (size?.width) {
    final width? when width > maxDecodedWidth => maxDecodedWidth.round(),
    _ => null,
  };
  return ResizeImage.resizeIfNeeded(cacheWidth, null, MemoryImage(bytes));
}

ImageProvider _stepThumbnailProvider(Uint8List bytes, double devicePixelRatio) {
  final wide = switch (imagePixelSize(bytes)) {
    final size? =>
      size.width / size.height > StepThumbnails.width / StepThumbnails.height,
    null => true,
  };
  return ResizeImage.resizeIfNeeded(
    wide ? null : (StepThumbnails.width * devicePixelRatio).round(),
    wide ? (StepThumbnails.height * devicePixelRatio).round() : null,
    MemoryImage(bytes),
  );
}

Future<void> _prewarmBlockAssets(
  List<ReplyImageBlock> blocks,
  FileOpenScope? files, {
  required double devicePixelRatio,
}) async {
  final contentFilePaths = <String>{};
  final thumbFilePaths = <String>{};
  final memoryProviders = <ImageProvider>[];
  for (final block in blocks) {
    switch (block) {
      case AssistantMarkdownImageBlock(:final markdown, :final blockRange):
        if (files != null) {
          for (final src in MarkdownView.imageSourcesInRange(
            markdown,
            blockRange: blockRange,
          )) {
            if (markdownImagePath(src, files) case final path?) {
              contentFilePaths.add(path);
            }
          }
        }
      case WorkFoldImageBlock(
        :final images,
        :final imageFiles,
        :final expanded,
      ):
        if (expanded) break;
        if (images.isNotEmpty) {
          for (final image in images.take(4)) {
            memoryProviders.add(
              _stepThumbnailProvider(image.image.bytes, devicePixelRatio),
            );
          }
        } else if (files != null) {
          thumbFilePaths.addAll(toolImageFilePaths(imageFiles, files).take(4));
        }
      case StepsFoldImageBlock(
        :final images,
        :final imageFiles,
        :final expanded,
      ):
        if (expanded) break;
        if (images.isNotEmpty) {
          for (final image in images.take(4)) {
            memoryProviders.add(
              _stepThumbnailProvider(image.image.bytes, devicePixelRatio),
            );
          }
        } else if (files != null) {
          thumbFilePaths.addAll(toolImageFilePaths(imageFiles, files).take(4));
        }
      case ChatItemImageBlock(
        item: UserMessageItem(fromAgent: null, :final images),
      ):
        for (final image in images) {
          memoryProviders.add(
            ResizeImage.resizeIfNeeded(
              (14.0 * 3).round(),
              null,
              MemoryImage(image.bytes),
            ),
          );
        }
      case ChatItemImageBlock(item: final ToolCallItem tool, :final expanded):
        if (tool.status == ToolStatus.failed) break;
        final fullSize = tool.kind == ToolKind.image || expanded;
        final inline = toolImages(tool);
        if (inline.isNotEmpty) {
          final shown = fullSize ? inline : inline.take(1);
          for (final image in shown) {
            memoryProviders.add(
              fullSize
                  ? _contentImageProvider(image.image.bytes, devicePixelRatio)
                  : _stepThumbnailProvider(image.image.bytes, devicePixelRatio),
            );
          }
        } else if (files != null) {
          final resolved = toolImageFilePaths(
            imageFilesOf(tool.kind, tool.path, tool.imageFiles),
            files,
          );
          if (fullSize) {
            contentFilePaths.addAll(resolved);
          } else {
            thumbFilePaths.addAll(resolved.take(1));
          }
        }
      case ChatItemImageBlock():
        break;
    }
  }
  final tasks = <Future<void> Function()>[
    if (files != null) ...[
      for (final path in contentFilePaths)
        () => _prewarmOneFileImage(
          files,
          path,
          providerFor: (bytes) =>
              _contentImageProvider(bytes, devicePixelRatio),
        ),
      for (final path in thumbFilePaths)
        () => _prewarmOneFileImage(
          files,
          path,
          providerFor: (bytes) =>
              _stepThumbnailProvider(bytes, devicePixelRatio),
        ),
    ],
    for (final provider in memoryProviders)
      () => _prewarmImageProvider(provider),
  ];
  await _runBounded(tasks, maxConcurrent: _maxPrewarmConcurrency);
}

Future<void> _runBounded(
  List<Future<void> Function()> tasks, {
  required int maxConcurrent,
}) async {
  if (tasks.isEmpty) return;
  var next = 0;
  final workerCount = math.min(maxConcurrent, tasks.length);
  Future<void> worker() async {
    while (next < tasks.length) {
      final task = tasks[next++];
      await task();
    }
  }

  await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
}

Future<void> _prewarmImageProvider(ImageProvider provider) async {
  try {
    final stream = provider.resolve(ImageConfiguration.empty);
    final done = Completer<void>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (_, _) {
        if (!done.isCompleted) done.complete();
      },
      onError: (_, _) {
        if (!done.isCompleted) done.complete();
      },
    );
    stream.addListener(listener);
    try {
      await done.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      // Proceed if decoding stalls.
    } finally {
      stream.removeListener(listener);
    }
  } on Object {
    // Unreadable image falls back to widget errorBuilder.
  }
}

Future<void> _waitOrTimeout(
  List<Future<void>> futures,
  Duration timeout,
) async {
  final timerDone = Completer<void>();
  final timer = Timer(timeout, () {
    if (!timerDone.isCompleted) timerDone.complete();
  });
  try {
    await Future.any([...futures, timerDone.future]);
  } finally {
    timer.cancel();
  }
}

Future<void> _prewarmAssetSvg(String asset, AssetBundle bundle) async {
  try {
    final loader = SvgAssetLoader(asset, assetBundle: bundle);
    await svg.cache.putIfAbsent(
      loader.cacheKey(null),
      () => loader.loadBytes(null),
    );
  } on Object {
    // Missing asset in a minimal test bundle: let SvgPicture handle fallback.
  }
}

Future<void> _prewarmOneFileImage(
  FileOpenScope files,
  String path, {
  required ImageProvider Function(Uint8List bytes) providerFor,
}) async {
  try {
    final image = await ChatFileImageCache.readOf(files, path).future;
    if (image == null) return;
    await _prewarmImageProvider(providerFor(image.bytes));
  } on Object {
    // Unreadable image falls back to its alt text or placeholder.
  }
}

/// Subtle BaoCode mark in the bottom-right corner of a copied reply image.
class _ReplyBrandingMark extends StatelessWidget {
  const _ReplyBrandingMark();

  @override
  Widget build(BuildContext context) {
    final color = AppColors.textFaint;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BaoCodeLogo(size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            'BaoCode',
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              height: 1.2,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Root [RenderObject] for offscreen snapshot layout: constrains its
/// [RenderRepaintBoundary] child to a tight logical [width] and unbounded
/// height so long replies lay out completely without a viewport.
class _OffscreenRoot extends RenderObject
    with RenderObjectWithChildMixin<RenderRepaintBoundary> {
  _OffscreenRoot(this.width, RenderRepaintBoundary child) {
    this.child = child;
  }

  final double width;

  @override
  bool get isRepaintBoundary => true;

  @override
  Rect get paintBounds => Offset.zero & (child?.size ?? Size.zero);

  @override
  Rect get semanticBounds => paintBounds;

  void prepareInitialFrame() {
    scheduleInitialLayout();
    scheduleInitialPaint(OffsetLayer()..attach(this));
  }

  Future<Uint8List?> toPng(double ratio) async {
    final source = layer! as OffsetLayer;
    Future<Uint8List?> capture(Rect rect, ui.ImageByteFormat format) async {
      final image = await source.toImage(rect, pixelRatio: ratio);
      try {
        final data = await image.toByteData(format: format);
        return data == null ? null : Uint8List.sublistView(data);
      } finally {
        image.dispose();
      }
    }

    final bounds = paintBounds;
    final pixelWidth = (bounds.width * ratio).ceil();
    final pixelHeight = (bounds.height * ratio).ceil();
    if (pixelHeight <= _maxTextureDimension &&
        pixelWidth * pixelHeight <= _maxTexturePixels) {
      return capture(bounds, ui.ImageByteFormat.png);
    }

    // Snapshot the same layout in strips. Position them in output pixels so
    // fractional scales never skip or repeat a row at a seam. Stitch on the
    // CPU: drawing the strips into another GPU image would hit the same limit.
    final result = img.Image(
      width: pixelWidth,
      height: pixelHeight,
      numChannels: 4,
    );
    final pixels = result.buffer.asUint8List();
    final stride = pixelWidth * 4;
    const stripHeight = _maxTexturePixels ~/ _maxTextureDimension;
    for (var y = 0; y < pixelHeight; y += stripHeight) {
      final rows = math.min(stripHeight, pixelHeight - y);
      final strip = await capture(
        Rect.fromLTWH(0, y / ratio, bounds.width, rows / ratio),
        ui.ImageByteFormat.rawStraightRgba,
      );
      if (strip == null) return null;
      // toImage rounds up, so only copy the requested rows.
      pixels.setRange(y * stride, (y + rows) * stride, strip);
    }
    return compute(_encodePng, result);
  }

  static Uint8List _encodePng(img.Image image) =>
      img.encodePng(image, filter: img.PngFilter.none, level: 3);

  @override
  void debugAssertDoesMeetConstraints() {}

  @override
  void performResize() {}

  @override
  void performLayout() {
    child?.layout(
      BoxConstraints(minWidth: width, maxWidth: width),
      parentUsesSize: true,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child case final child?) {
      context.paintChild(child, offset);
    }
  }
}
