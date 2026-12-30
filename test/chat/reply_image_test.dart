import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:bao_editor/textmate/textmate_syntax.dart';
import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/widgets/code_citation.dart';
import 'package:baocode/chat/widgets/content_image.dart';
import 'package:baocode/chat/widgets/copy_button.dart';
import 'package:baocode/chat/widgets/mermaid_code_block.dart';
import 'package:baocode/chat/widgets/reply_image.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/ide/ide_color_theme_picker.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/platform/app_platform.dart';
import 'package:baocode/settings/pages/appearance_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/workbench_theme.dart'
    show WorkbenchThemeService, themeColors;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _RecordingSettings extends UserSettings {
  _RecordingSettings() : super('/unused/settings.json');

  final written = <String, Object?>{};

  @override
  Future<void> update(String key, Object? value) async {
    written[key] = value;
  }
}

class _FakeThemes extends ChangeNotifier implements IdeColorThemeController {
  @override
  List<IdeColorThemeEntry> get colorThemes => const [];

  @override
  String get colorThemeId => 'Dark 2026';

  @override
  Future<void> setColorTheme(String id, {bool preview = false}) async {}

  @override
  Future<void> restoreColorThemePreview() async {}
}

class _Feed extends ChangeNotifier implements ChatFeed {
  _Feed(this.items);

  final List<ChatItem> items;

  @override
  int get itemCount => items.length;
  @override
  ChatItem itemAt(int index) => items[index];
  @override
  bool get isStreaming => false;
  @override
  bool get isUnprompted => false;
  @override
  bool get canEditMessages => false;
  @override
  ({int index, ComposerDraft draft})? get editing => null;
  @override
  set editing(({int index, ComposerDraft draft})? value) {}
  @override
  void editMessage(int index, ComposerMessage message, {UserPlace? from}) {}
  @override
  VoidCallback? moveToBackgroundAt(int index) => null;
  @override
  VoidCallback? stopAt(int index) => null;
}

Future<void> _pump(WidgetTester tester, Widget child, {Locale? locale}) =>
    tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: buildAppTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      ),
    );

Future<({int width, int height, Color corner, bool hasInk, bool hasColor})>
_inspectPng(ImageAttachment image, {Color? targetColor}) async {
  final codec = await ui.instantiateImageCodec(image.bytes);
  final frame = await codec.getNextFrame();
  final decoded = frame.image;
  try {
    final pixels = (await decoded.toByteData())!;
    final corner = Color.fromARGB(
      pixels.getUint8(3),
      pixels.getUint8(0),
      pixels.getUint8(1),
      pixels.getUint8(2),
    );
    var hasInk = false;
    var hasColor = false;
    final tr = targetColor == null ? 0 : (targetColor.r * 255).round();
    final tg = targetColor == null ? 0 : (targetColor.g * 255).round();
    final tb = targetColor == null ? 0 : (targetColor.b * 255).round();
    for (var i = 0; i < pixels.lengthInBytes; i += 4) {
      final r = pixels.getUint8(i);
      final g = pixels.getUint8(i + 1);
      final b = pixels.getUint8(i + 2);
      final a = pixels.getUint8(i + 3);
      if (a != (corner.a * 255).round() ||
          r != (corner.r * 255).round() ||
          g != (corner.g * 255).round() ||
          b != (corner.b * 255).round()) {
        hasInk = true;
      }
      if (targetColor != null &&
          (r - tr).abs() <= 4 &&
          (g - tg).abs() <= 4 &&
          (b - tb).abs() <= 4) {
        hasColor = true;
      }
    }
    return (
      width: decoded.width,
      height: decoded.height,
      corner: corner,
      hasInk: hasInk,
      hasColor: hasColor,
    );
  } finally {
    decoded.dispose();
    codec.dispose();
  }
}

void main() {
  tearDown(() {
    ReplyImageBranding.shown.value = true;
    debugWriteReplyImage = null;
  });

  group('ReplyImageBranding setting', () {
    test('defaults to on, writes false when off, and follows changes', () {
      expect(ReplyImageBranding.parse(null), isTrue);
      expect(ReplyImageBranding.parse(true), isTrue);
      expect(ReplyImageBranding.parse(false), isFalse);
      expect(ReplyImageBranding.setting(true), isNull);
      expect(ReplyImageBranding.setting(false), isFalse);

      final changes = ChangeNotifier();
      addTearDown(changes.dispose);
      Object? value = false;
      ReplyImageBranding.follow(changes, () => value);
      expect(ReplyImageBranding.shown.value, isFalse);
      value = null;
      changes.notifyListeners();
      expect(ReplyImageBranding.shown.value, isTrue);
    });

    testWidgets(
      'AppearanceSettingsPage toggles ReplyImageBranding.shown and writes '
      'settings.json',
      (tester) async {
        tester.view
          ..physicalSize = const Size(900, 2400)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final themes = _FakeThemes();
        final settings = _RecordingSettings();
        addTearDown(themes.dispose);
        addTearDown(settings.dispose);
        await _pump(
          tester,
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: AppearanceSettingsPage(
              themes: themes,
              changes: themes,
              settings: settings,
            ),
          ),
        );
        await tester.pump();

        final label = find.text('Reply Image Branding');
        expect(label, findsOneWidget);
        expect(ReplyImageBranding.shown.value, isTrue);

        await tester.tap(label);
        await tester.pump();
        expect(ReplyImageBranding.shown.value, isFalse);
        expect(settings.written[ReplyImageBranding.settingKey], isFalse);

        await tester.tap(label);
        await tester.pump();
        expect(ReplyImageBranding.shown.value, isTrue);
        expect(
          settings.written.containsKey(ReplyImageBranding.settingKey),
          isTrue,
        );
        expect(settings.written[ReplyImageBranding.settingKey], isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 20));
      },
    );
  });

  group('replyImagePixelRatio', () {
    test('keeps 2x past a single texture and limits the final bitmap', () {
      expect(replyImagePixelRatio(const Size(776, 1200)), 2.0);
      expect(replyImagePixelRatio(const Size(776, 6000)), 2.0);
      expect(replyImagePixelRatio(const Size(776, 10000)), 2.0);

      final ratio = replyImagePixelRatio(const Size(1096, 16000))!;
      expect(ratio, greaterThan(1.35));
      expect(
        (1096 * ratio).ceil() * (16000 * ratio).ceil(),
        lessThanOrEqualTo(32 * 1024 * 1024),
      );
    });

    testWidgets('rounded Windows bitmap fits the 64 MiB clipboard limit', (
      tester,
    ) async {
      const size = Size(776.5, 10000.5);
      final ratio = replyImagePixelRatio(size)!;
      expect(ratio, greaterThan(1.4));
      expect(
        (size.width * ratio).ceil() * (size.height * ratio).ceil() * 4,
        lessThanOrEqualTo(64 * 1024 * 1024),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    test('preserves the reply length limit and explicit lower targets', () {
      final edge = replyImagePixelRatio(const Size(776, 32768))!;
      expect(edge, 1.0);
      expect(replyImagePixelRatio(const Size(776, 32769)), isNull);
      expect(replyImagePixelRatio(const Size(20000, 20000)), isNull);
      expect(replyImagePixelRatio(const Size(776, 32768), target: 0.1), 0.1);
      expect(replyImagePixelRatio(const Size(776, 90000), target: 0.1), isNull);
    });
  });

  group('renderMarkdownReplyImage', () {
    testWidgets('renders markdown with conversation background, ink, and toggleable '
        'BaoCode branding', (tester) async {
      late BuildContext captured;
      await _pump(
        tester,
        Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      );

      const markdown = '''
# Summary

Here is a **rendered** reply with `inlineCode`, a list, and a table:

- First item
- Second item

| Column A | Column B | Column C | Column D |
| --- | --- | --- | --- |
| Alpha value that is fairly long | Beta value | Gamma value | Delta value |

> Quoted note
''';

      final result = await tester.runAsync(() async {
        final withBrand = await renderMarkdownReplyImage(
          captured,
          markdown,
          contentWidth: 640,
          branding: true,
        );
        final withoutBrand = await renderMarkdownReplyImage(
          captured,
          markdown,
          contentWidth: 640,
          branding: false,
        );
        expect(withBrand, isNotNull);
        expect(withoutBrand, isNotNull);
        return (
          withBrand: await _inspectPng(withBrand!),
          withoutBrand: await _inspectPng(withoutBrand!),
        );
      });

      final expectedBackground = themeColors['editor.background'].withValues(
        alpha: 1.0,
      );
      // 640 content + 2 * 28 horizontal padding = 696 logical px -> 1392 at 2x.
      expect(result!.withBrand.width, (640 + 56) * 2);
      expect(result.withBrand.corner, expectedBackground);
      expect(result.withBrand.hasInk, isTrue);
      expect(result.withoutBrand.width, (640 + 56) * 2);
      expect(result.withoutBrand.corner, expectedBackground);
      expect(result.withoutBrand.hasInk, isTrue);
      // Branding footer adds vertical space in the bottom-right corner.
      expect(result.withBrand.height, greaterThan(result.withoutBrand.height));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'copies every line of a tall reply at 2x or the Windows bitmap limit',
      (tester) async {
        const body = SizedBox.shrink(key: ValueKey('reply'));
        await _pump(tester, body);
        final context = tester.element(find.byWidget(body));
        const lines = 180;
        final markdown = '${'M\n\n' * (lines - 1)}MMMMMMMM';
        late ImageAttachment copied;
        debugWriteReplyImage = (image) async {
          copied = image;
          return true;
        };

        await tester.runAsync(() async {
          final ok = await copyMarkdownReplyAsImage(
            context,
            markdown,
            contentWidth: 900,
            branding: false,
          );
          expect(ok, isTrue);
          final codec = await ui.instantiateImageCodec(copied.bytes);
          final image = (await codec.getNextFrame()).image;
          try {
            expect(image.height, greaterThan(8192));
            if (AppPlatform.isWindows) {
              expect(
                image.width * image.height,
                inInclusiveRange(16000000, 16 * 1024 * 1024),
              );
            } else {
              expect(image.width, (900 + 56) * 2);
            }
            final pixels = (await image.toByteData())!;
            // Count bands of ink, not individual strokes. Only the final
            // paragraph extends beyond the first glyph.
            final background = pixels.getUint32(0);
            bool ink(int y, int from, int to) {
              for (var x = from; x < to; x++) {
                if (pixels.getUint32((y * image.width + x) * 4) != background) {
                  return true;
                }
              }
              return false;
            }

            var count = 0;
            var lastWideLine = 0;
            var inLine = false;
            // At fractional scale only the outermost row may be partially filled.
            for (var y = 0; y < image.height - 1; y++) {
              expect(
                pixels.getUint32(y * image.width * 4),
                background,
                reason: 'row $y',
              );
              final hasInk = ink(y, 56, 96);
              if (hasInk && !inLine) count++;
              if (ink(y, 96, 180)) lastWideLine = count;
              inLine = hasInk;
            }
            expect(count, lines);
            expect(lastWideLine, lines);
          } finally {
            image.dispose();
            codec.dispose();
          }
        });
        expect(tester.takeException(), isNull);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }),
    );

    testWidgets(
      'waits for async syntax highlighting and wraps long code lines',
      (tester) async {
        const highlightColor = Color(0xFF00E5FF);
        late BuildContext captured;
        await _pump(
          tester,
          CodeCitationScope(
            colorizeBlock: (language, code) async {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              return [
                for (final line in code.split('\n'))
                  [
                    TextSpan(
                      text: line,
                      style: const TextStyle(color: highlightColor),
                    ),
                  ],
              ];
            },
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        const shortCode = '```dart\nfinal x = 1;\n```';
        final longLine =
            'final veryLongIdentifier = "${'abcdef0123456789' * 12}";';
        final longCode = '```dart\n$longLine\n```';

        final result = await tester.runAsync(() async {
          final shortImg = await renderMarkdownReplyImage(
            captured,
            shortCode,
            contentWidth: 520,
            branding: false,
          );
          final longImg = await renderMarkdownReplyImage(
            captured,
            longCode,
            contentWidth: 520,
            branding: false,
          );
          expect(shortImg, isNotNull);
          expect(longImg, isNotNull);
          return (
            short: await _inspectPng(shortImg!, targetColor: highlightColor),
            long: await _inspectPng(longImg!, targetColor: highlightColor),
          );
        });

        expect(result!.short.hasColor, isTrue);
        expect(result.long.hasColor, isTrue);
        // Wrapped long code line grows taller instead of clipping sideways.
        expect(result.long.height, greaterThan(result.short.height));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('drains uncached Mermaid diagrams instead of placeholders', (
      tester,
    ) async {
      MermaidCodeBlock.clearCache();
      late BuildContext captured;
      await _pump(
        tester,
        Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      );

      const mermaidMd = '''
```mermaid
flowchart LR
  A[Start] --> B[End]
```
''';
      final sw = Stopwatch()..start();
      final result = await tester.runAsync(() async {
        final img = await renderMarkdownReplyImage(
          captured,
          mermaidMd,
          contentWidth: 520,
          branding: false,
        );
        expect(img, isNotNull);
        return _inspectPng(img!);
      });
      sw.stop();

      expect(MermaidCodeBlock.hasPendingRenders, isFalse);
      expect(result!.hasInk, isTrue);
      // Must finish via drainNextRender rather than hitting the 3s timeout.
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(tester.takeException(), isNull);
    });

    testWidgets('returns null for blank markdown', (tester) async {
      late BuildContext captured;
      await _pump(
        tester,
        Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      );
      final image = await tester.runAsync(
        () => renderMarkdownReplyImage(captured, '   \n  '),
      );
      expect(image, isNull);
    });

    testWidgets(
      'waits for async FileExistence, FileIcon SVGs, FileImageChip, and ContentImage without shimmer freeze',
      (tester) async {
        Uint8List solidPng(int r, int g, int b) {
          final pic = img.Image(width: 24, height: 24);
          img.fill(pic, color: img.ColorRgba8(r, g, b, 255));
          return Uint8List.fromList(img.encodePng(pic));
        }

        const chipColor = Color(0xFFFF00AA);
        const inlineColor = Color(0xFF00EEFF);
        final chipBytes = solidPng(255, 0, 170);
        final inlineBytes = solidPng(0, 238, 255);

        ChatFileImageCache.clear();
        addTearDown(ChatFileImageCache.clear);

        final existence = FileExistence((path) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return path.endsWith('/lib/main.dart');
        });
        addTearDown(existence.dispose);

        late BuildContext captured;
        await _pump(
          tester,
          FileOpenScope(
            root: '/repo',
            onOpen: (_) {},
            existence: existence,
            readBytes: (path) async {
              await Future<void>.delayed(const Duration(milliseconds: 25));
              if (path.endsWith('/chip.png')) return chipBytes;
              if (path.endsWith('/inline.png')) return inlineBytes;
              throw StateError('unexpected path: $path');
            },
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.pump();

        svg.cache.clear();
        PaintingBinding.instance.imageCache.clear();

        const markdown = '''
Updated `lib/main.dart` and attached [shot](chip.png):

![inline preview](inline.png)
''';

        final stats = await tester.runAsync(() async {
          final rendered = await renderMarkdownReplyImage(
            captured,
            markdown,
            contentWidth: 640,
            branding: true,
          );
          expect(rendered, isNotNull);
          return (
            chip: await _inspectPng(rendered!, targetColor: chipColor),
            inline: await _inspectPng(rendered, targetColor: inlineColor),
          );
        });

        expect(
          existence.known('/repo/lib/main.dart'),
          isTrue,
          reason: 'async FileExistence check must finish before snapshot',
        );
        expect(
          stats!.chip.hasColor,
          isTrue,
          reason: 'FileImageChip thumbnail must render real image pixels',
        );
        expect(
          stats.inline.hasColor,
          isTrue,
          reason:
              'MarkdownImage ContentImage must paint image instead of shimmer',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders real TextMate syntax token colors for MarkdownCodeBlock and CodeCitationCard',
      (tester) async {
        const snippet = '''
// Compute Fibonacci sum
const label = 'reply_snapshot';
final total = 42;
Future<int> run() async => total;''';
        const markdown =
            '''
Fenced block:

```dart
$snippet
```

Cited file:

```10:13:lib/example.dart
$snippet
```
''';

        late TextMateSyntax syntax;
        late BuildContext highlightedCtx;
        late BuildContext plainCtx;
        await _pump(
          tester,
          Column(
            children: [
              CodeCitationScope(
                syntax: () => syntax,
                colorize: (p, c) => syntax.colorizeForPath(p, c),
                colorizeBlock: (l, c) => syntax.colorize(l, c, snippet: true),
                child: Builder(
                  builder: (context) {
                    highlightedCtx = context;
                    return const SizedBox.shrink();
                  },
                ),
              ),
              Builder(
                builder: (context) {
                  plainCtx = context;
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        );
        await tester.pump();

        final result = await tester.runAsync(() async {
          syntax = TextMateSyntax(themes: WorkbenchThemeService.instance);
          try {
            final spans = await syntax.colorize('dart', snippet, snippet: true);
            expect(spans, isNotNull);
            final plainFg = themeColors['editor.foreground'].toARGB32();
            final bg = themeColors['editor.background'].toARGB32();
            final targets = <Color>[];
            final seen = <int>{};
            for (final line in spans!) {
              for (final span in line) {
                if ((span.text ?? '').trim().isEmpty) continue;
                final color = span.style?.color;
                if (color == null) continue;
                final argb = color.toARGB32();
                if (argb == plainFg || argb == bg) continue;
                if (seen.add(argb)) targets.add(color);
              }
            }
            expect(targets.length, greaterThanOrEqualTo(3));

            final highlighted = await renderMarkdownReplyImage(
              highlightedCtx,
              markdown,
              contentWidth: 680,
              branding: false,
            );
            final plain = await renderMarkdownReplyImage(
              plainCtx,
              markdown,
              contentWidth: 680,
              branding: false,
            );
            expect(highlighted, isNotNull);
            expect(plain, isNotNull);

            Future<Set<int>> matched(ImageAttachment pic) async {
              final found = <int>{};
              final codec = await ui.instantiateImageCodec(pic.bytes);
              final frame = await codec.getNextFrame();
              final decoded = frame.image;
              try {
                final pixels = (await decoded.toByteData())!;
                for (var i = 0; i < pixels.lengthInBytes; i += 4) {
                  final r = pixels.getUint8(i);
                  final g = pixels.getUint8(i + 1);
                  final b = pixels.getUint8(i + 2);
                  for (final t in targets) {
                    final argb = t.toARGB32();
                    if (found.contains(argb)) continue;
                    if ((r - (t.r * 255).round()).abs() <= 16 &&
                        (g - (t.g * 255).round()).abs() <= 16 &&
                        (b - (t.b * 255).round()).abs() <= 16) {
                      found.add(argb);
                    }
                  }
                }
              } finally {
                decoded.dispose();
                codec.dispose();
              }
              return found;
            }

            return (
              highlighted: await matched(highlighted!),
              plain: await matched(plain!),
            );
          } finally {
            syntax.dispose();
          }
        });

        expect(
          result!.highlighted.difference(result.plain).length,
          greaterThanOrEqualTo(3),
          reason: 'Markdown code blocks and code citations must paint real TextMate syntax token colors',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('TurnFooter copy-as-image button', () {
    testWidgets(
      'clicking CopyImageButton in ChatHistoryView copies PNG and shows copied state',
      (tester) async {
        tester.view
          ..physicalSize = const Size(900, 700)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final written = Completer<ImageAttachment>();
        var writes = 0;
        debugWriteReplyImage = (image) async {
          writes++;
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        final feed = _Feed([
          const UserMessageItem(text: 'Hello', worked: Duration(seconds: 1)),
          const AssistantTextItem(
            '# Hello\n\nRendered **markdown** reply.',
            finalReply: true,
          ),
        ]);
        addTearDown(feed.dispose);

        await _pump(tester, ChatHistoryView(feed: feed));
        await tester.pump();

        expect(find.byType(CopyButton), findsOneWidget);
        final imageButton = find.byType(CopyImageButton);
        expect(imageButton, findsOneWidget);

        final initialHover = tester.widget<IdeHover>(
          find.descendant(of: imageButton, matching: find.byType(IdeHover)),
        );
        expect(initialHover.message, 'Copy as Image');

        // Rapid double-tap only triggers one render/write while in flight.
        await tester.tap(imageButton);
        await tester.tap(imageButton);
        await tester.pump();

        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!written.isCompleted && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(written.isCompleted, isTrue);
        expect(writes, 1);
        final copied = await written.future;

        expect(copied.mediaType, 'image/png');
        expect(copied.bytes, isNotEmpty);

        await tester.pump();
        final hover = tester.widget<IdeHover>(
          find.descendant(of: imageButton, matching: find.byType(IdeHover)),
        );
        expect(hover.message, 'Copied');
        // Let the 1500ms copied-state timer finish cleanly.
        await tester.pump(const Duration(milliseconds: 1600));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'standalone TurnFooter shows localized Chinese tooltip on CopyImageButton',
      (tester) async {
        final written = Completer<ImageAttachment>();
        debugWriteReplyImage = (image) async {
          if (!written.isCompleted) written.complete(image);
          return true;
        };

        await _pump(
          tester,
          const Center(child: TurnFooter(answer: '你好 **BaoCode**')),
          locale: const Locale('zh'),
        );
        await tester.pump();

        expect(find.byType(CopyButton), findsOneWidget);
        final imageButton = find.byType(CopyImageButton);
        expect(imageButton, findsOneWidget);

        final hover = tester.widget<IdeHover>(
          find.descendant(of: imageButton, matching: find.byType(IdeHover)),
        );
        expect(hover.message, '复制为图片');

        await tester.tap(imageButton);
        await tester.pump();

        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!written.isCompleted && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(written.isCompleted, isTrue);
        final copied = await written.future;

        expect(copied.mediaType, 'image/png');
        await tester.pump(const Duration(milliseconds: 1600));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
