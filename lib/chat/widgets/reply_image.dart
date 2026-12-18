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
import '../side_panel/file_open.dart';
import 'code_citation.dart';
import 'content_image.dart';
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

/// Override for clipboard image writing in tests.
@visibleForTesting
Future<bool> Function(ImageAttachment image)? debugWriteReplyImage;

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
  final writer = debugWriteReplyImage ?? WindowControls.writePasteboardImage;
  return writer(image);
}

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
    if (fileScope != null)
      _prewarmMarkdownImages(
        markdown,
        fileScope,
        devicePixelRatio: targetRatio,
      ),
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
          MarkdownView(markdown),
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
        await Future.any([
          asyncTick!.future,
          dirtyTick!.future,
          Future<void>.delayed(remaining),
        ]);
        if (dirty) pump();
        continue;
      }
      // Give one short event-loop turn for uncached SVG file icons (if any)
      // on the first idle check; exit right away once quiescent.
      if (passes == 1 && fileScope != null) {
        dirtyTick ??= Completer<void>();
        await Future.any([
          dirtyTick!.future,
          Future<void>.delayed(const Duration(milliseconds: 16)),
        ]);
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

Future<void> _prewarmMarkdownImages(
  String markdown,
  FileOpenScope files, {
  required double devicePixelRatio,
}) async {
  final sources = MarkdownView.imageSources(markdown);
  if (sources.isEmpty) return;
  final paths = <String>{
    for (final src in sources) ?markdownImagePath(src, files),
  };
  if (paths.isEmpty) return;
  final maxDecodedWidth = contentImageMaxWidth * devicePixelRatio;
  await Future.wait([
    for (final path in paths)
      _prewarmOneImage(files, path, maxDecodedWidth: maxDecodedWidth),
  ]);
}

Future<void> _prewarmOneImage(
  FileOpenScope files,
  String path, {
  required double maxDecodedWidth,
}) async {
  try {
    final image = await ChatFileImageCache.readOf(files, path).future;
    if (image == null) return;
    final size = imagePixelSize(image.bytes);
    final cacheWidth = switch (size?.width) {
      final width? when width > maxDecodedWidth => maxDecodedWidth.round(),
      _ => null,
    };
    final provider = ResizeImage.resizeIfNeeded(
      cacheWidth,
      null,
      MemoryImage(image.bytes),
    );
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
      // Proceed with placeholder if a huge/corrupt image stalls decoding.
    } finally {
      stream.removeListener(listener);
    }
  } on Object {
    // Unreadable image falls back to its alt text inside MarkdownImage.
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
