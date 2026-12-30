import 'dart:convert';
import 'dart:typed_data';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/step_folds.dart';
import 'package:baocode/chat/widgets/content_image.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/chat/widgets/web_step_icons.dart';
import 'package:baocode/icons/icon_library.dart';
import 'package:baocode/icons/site_icons.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+'
    'ip1sAAAAASUVORK5CYII=';

final _pngBytes = Uint8List.fromList(base64Decode(_pixel));

Uint8List _svgBytes(String color) => Uint8List.fromList(
  utf8.encode(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">'
    '<circle cx="8" cy="8" r="7" fill="$color"/></svg>',
  ),
);

Future<SiteIcons> _siteIconsWith(
  WidgetTester tester,
  Iterable<String> hosts,
) async => (await tester.runAsync(() async {
  final library = IconLibrary();
  var i = 0;
  for (final host in hosts) {
    final color =
        '#${(0x336699 + i * 0x112233).toRadixString(16).substring(0, 6)}';
    await library.add(_svgBytes(color), name: host);
    i++;
  }
  return SiteIcons(library: library, fetch: (_, _) async => null);
}))!;

void main() {
  late SiteIcons previous;

  setUp(() {
    previous = SiteIcons.current;
  });

  tearDown(() {
    SiteIcons.current = previous;
  });

  group('webSearchResultSites', () {
    test('reads the whole entries of a list cut short', () {
      final links = jsonEncode([
        {'title': 'A', 'url': 'https://a.example/one'},
        {'title': 'B', 'url': 'https://b.example/two'},
        {'title': 'C', 'url': 'https://c.example/three'},
      ]);
      final cut = links.substring(0, links.indexOf('c.example') + 3);
      expect(
        webSearchResultSites(
          'Web search results for query: "x"\n\n'
          'Links: $cut…',
        ).map((u) => u.host),
        ['a.example', 'b.example'],
      );
    });

    test("skips search engines' own redirect links", () {
      final output =
          'Links: ${jsonEncode([
            {'title': 'Brave', 'url': 'https://search.brave.com/go/v1/AfJz3j'},
            {'title': '360', 'url': 'https://www.so.com/link?m=eVRDD4IRRT4'},
            {'title': 'Sogou', 'url': 'https://www.sogou.com/link?url=hedJ'},
            {'title': 'Bing', 'url': 'https://www.bing.com/ck/a?!&&p=1&u=a1'},
            {'title': 'DDG', 'url': 'https://duckduckgo.com/l/?uddg=https'},
            {'title': 'Real', 'url': 'https://en.wikipedia.org/wiki/2026'},
            {'title': 'Brave itself', 'url': 'https://brave.com/search/'},
          ])}';
      expect(webSearchResultSites(output).map((u) => u.host), [
        'en.wikipedia.org',
        'brave.com',
      ]);
    });

    test('parses Results: and Links: JSON lines and deduplicates by host', () {
      final resultsOutput =
          'Search results for "flutter":\n\n'
          'Results: ${jsonEncode([
            {'title': 'Dart', 'url': 'https://dart.dev/docs'},
            {'title': 'Dart guides', 'url': 'https://DART.DEV/guides'},
            {'title': 'Flutter', 'url': 'https://flutter.dev/'},
          ])}\n\nSummary text.';
      expect(webSearchResultSites(resultsOutput).map((u) => u.host).toList(), [
        'dart.dev',
        'flutter.dev',
      ]);

      final linksOutput =
          'Web search results for query: "pub"\n\n'
          'Links: ${jsonEncode([
            {'title': 'Pub', 'url': 'https://pub.dev/packages'},
            {'title': 'Invalid', 'url': 'not a url'},
          ])}';
      expect(webSearchResultSites(linksOutput).map((u) => u.host).toList(), [
        'pub.dev',
      ]);
    });

    test('resolves Google Grounding redirect URLs from domain titles only', () {
      final output =
          'Results: ${jsonEncode([
            {'title': 'huggingface.co', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/AAA'},
            {'title': 'Q2BStudio.com', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/BBB'},
            {'title': 'Not a domain title', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/CCC'},
            {'title': 'localhost', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/DDD'},
            {'title': 'huggingface.co', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/EEE'},
          ])}';
      expect(webSearchResultSites(output), [
        Uri.parse('https://huggingface.co'),
        Uri.parse('https://q2bstudio.com'),
      ]);
    });

    test('returns empty for null, empty, or malformed output', () {
      expect(webSearchResultSites(null), isEmpty);
      expect(webSearchResultSites(''), isEmpty);
      expect(webSearchResultSites('Results: [not json'), isEmpty);
      expect(webSearchResultSites('No links here'), isEmpty);
    });
  });

  group('foldWebIcons', () {
    test('deduplicates searches to one globe and fetches by host', () {
      final icons = foldWebIcons([
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebSearch',
          target: 'first query',
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://dart.dev/docs',
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebSearch',
          target: 'second query',
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://DART.DEV/guides',
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://flutter.dev',
          status: ToolStatus.failed,
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://pub.dev',
        ),
      ]);
      expect(icons, [
        const FoldWebSearchIcon(),
        FoldWebSiteIcon(Uri.parse('https://dart.dev/docs')),
        FoldWebSiteIcon(Uri.parse('https://pub.dev')),
      ]);
    });

    test('uses WebSearch result sites and deduplicates with WebFetch', () {
      final output =
          'Results: ${jsonEncode([
            {'title': 'huggingface.co', 'url': 'https://vertexaisearch.cloud.google.com/grounding-api-redirect/1'},
            {'title': 'Dart', 'url': 'https://dart.dev/docs'},
          ])}';
      final icons = foldWebIcons([
        ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebSearch',
          target: 'query',
          output: output,
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://dart.dev/guides',
        ),
        const ToolCallItem(
          kind: ToolKind.web,
          tool: 'WebFetch',
          target: 'https://pub.dev',
        ),
      ]);
      expect(icons, [
        FoldWebSiteIcon(Uri.parse('https://huggingface.co')),
        FoldWebSiteIcon(Uri.parse('https://dart.dev/docs')),
        FoldWebSiteIcon(Uri.parse('https://pub.dev')),
      ]);
    });

    test('includes browser icon for local/tab actions and site favicons for public URLs', () {
      expect(
        foldWebIcons(const [
          ToolCallItem(
            kind: ToolKind.browser,
            tool: 'browser_open',
            target: 'localhost:3000',
            input: {'url': 'http://localhost:3000'},
          ),
          ToolCallItem(
            kind: ToolKind.browser,
            tool: 'browser_click',
            target: 'Submit',
          ),
        ]),
        [const FoldWebBrowserIcon()],
      );

      final withSite = foldWebIcons(const [
        ToolCallItem(kind: ToolKind.browser, tool: 'browser_tabs', target: ''),
        ToolCallItem(
          kind: ToolKind.browser,
          tool: 'browser_open',
          target: 'github.com/flutter/flutter',
          input: {'url': 'https://github.com/flutter/flutter'},
        ),
        ToolCallItem(
          kind: ToolKind.browser,
          tool: 'browser_snapshot',
          target: 'Flutter',
          output: 'Title: Flutter\nURL: https://docs.flutter.dev/ui\nElements:',
        ),
        ToolCallItem(
          kind: ToolKind.browser,
          tool: 'browser_click',
          target: 'Docs',
        ),
      ]);
      expect(withSite, [
        FoldWebSiteIcon(Uri.parse('https://github.com/flutter/flutter')),
        FoldWebSiteIcon(Uri.parse('https://docs.flutter.dev/ui')),
      ]);
      expect((withSite.first as FoldWebSiteIcon).fromBrowser, isTrue);
    });
  });

  group('ToolCallRow web icons', () {
    testWidgets(
      'WebSearch shows globe icon; WebFetch shows favicon only if present',
      (tester) async {
        SiteIcons.current = await _siteIconsWith(tester, ['dart.dev']);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: const Scaffold(
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ToolCallRow(
                    kind: ToolKind.web,
                    tool: 'WebSearch',
                    label: 'Searched the web',
                    target: 'Flutter 2026',
                  ),
                  ToolCallRow(
                    kind: ToolKind.web,
                    tool: 'WebFetch',
                    target: 'https://dart.dev',
                  ),
                  ToolCallRow(
                    kind: ToolKind.web,
                    tool: 'WebFetch',
                    target: 'https://no-icon.example',
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final rows = find.byType(ToolCallRow);
        expect(
          find.descendant(of: rows.at(0), matching: find.byType(SvgPicture)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: rows.at(1), matching: find.byType(SvgPicture)),
          findsOneWidget,
        );
        // Without a site favicon, falls back to the globe icon.
        expect(
          find.descendant(of: rows.at(2), matching: find.byType(SvgPicture)),
          findsOneWidget,
        );
      },
    );

    testWidgets('a site icon stands on a plate picked by how light it is', (
      tester,
    ) async {
      final library = IconLibrary();
      final dark = (await tester.runAsync(
        () => library.add(_svgBytes('#000000'), name: 'dark'),
      ))!;
      final light = (await tester.runAsync(
        () => library.add(_svgBytes('#ffffff'), name: 'light'),
      ))!;
      final mid = (await tester.runAsync(
        () => library.add(_svgBytes('#336699'), name: 'mid'),
      ))!;
      expect(dark.luminance, isNotNull);
      expect(dark.luminance, lessThan(0.25));
      expect(light.luminance, greaterThan(0.75));
      expect(mid.luminance, inInclusiveRange(0.3, 0.55));

      Future<Color> plateOf(IconImage image) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Center(child: webSiteFaviconBadge(image)),
          ),
        );
        final container = tester.widget<Container>(
          find
              .descendant(
                of: find.byType(Center),
                matching: find.byType(Container),
              )
              .first,
        );
        return (container.decoration! as BoxDecoration).color!;
      }

      final surface = AppColors.conversationSurface.computeLuminance();
      // A dark mark on a light plate.
      expect(
        (await plateOf(dark)).computeLuminance(),
        greaterThan(surface + 0.2),
      );
      // A light mark on a dark one.
      expect((await plateOf(light)).computeLuminance(), lessThan(surface));
      // Anything between on the faint plate of the header's badges.
      expect((await plateOf(mid)).computeLuminance(), closeTo(surface, 0.08));
    });

    testWidgets(
      'WebSearch row shows stacked result site icons when collapsed and hides when expanded',
      (tester) async {
        SiteIcons.current = await _siteIconsWith(tester, [
          'a.example',
          'b.example',
          'c.example',
          'd.example',
          'e.example',
          'f.example',
        ]);
        final output =
            'Results: ${jsonEncode([
              for (final host in ['a.example', 'b.example', 'c.example', 'd.example', 'e.example', 'f.example']) {'title': host, 'url': 'https://$host/article'},
            ])}';

        Widget buildRow({required bool expanded}) => MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: ToolCallRow(
              kind: ToolKind.web,
              tool: 'WebSearch',
              label: 'Searched the web',
              target: 'latest models',
              output: output,
              expanded: expanded,
              onToggle: () {},
            ),
          ),
        );

        await tester.pumpWidget(buildRow(expanded: false));
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(StepWebIcons),
            matching: find.byType(Positioned),
          ),
          findsNWidgets(5),
        );
        expect(find.text('+1'), findsOneWidget);

        await tester.pumpWidget(buildRow(expanded: true));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(StepWebIcons),
            matching: find.byType(Positioned),
          ),
          findsNothing,
        );
      },
    );
  });

  group('folded web icons', () {
    final image = ImageAttachment(bytes: _pngBytes, mediaType: 'image/png');

    testWidgets('stacks up to 5 badges with +n and renders before images', (
      tester,
    ) async {
      SiteIcons.current = await _siteIconsWith(tester, [
        'a.example',
        'b.example',
        'c.example',
        'd.example',
        'e.example',
        'f.example',
      ]);

      final webIcons = <FoldWebIcon>[
        const FoldWebSearchIcon(),
        FoldWebSiteIcon(Uri.parse('https://a.example')),
        FoldWebSiteIcon(Uri.parse('https://missing.example')),
        FoldWebSiteIcon(Uri.parse('https://b.example')),
        FoldWebSiteIcon(Uri.parse('https://c.example')),
        FoldWebSiteIcon(Uri.parse('https://d.example')),
        FoldWebSiteIcon(Uri.parse('https://e.example')),
        FoldWebSiteIcon(Uri.parse('https://f.example')),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: WorkFoldLine(
              worked: const Duration(seconds: 41),
              edits: (files: 0, added: 0, removed: 0),
              webIcons: webIcons,
              images: [(image: image, file: null)],
              expanded: false,
              onToggle: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      // 1 globe + 6 sites with favicons + 1 missing-favicon fallback = 8 badges
      // -> 5 stacked + "+3".
      final stack = find.descendant(
        of: find.byType(StepWebIcons),
        matching: find.byType(Positioned),
      );
      expect(stack, findsNWidgets(5));
      expect(find.text('+3'), findsOneWidget);

      // Stacked web icons appear before image thumbnails.
      final webRect = tester.getRect(find.byType(StepWebIcons));
      final thumbRect = tester.getRect(find.byType(StepThumbnails));
      expect(webRect.right, lessThanOrEqualTo(thumbRect.left));
    });

    testWidgets('hides stacked badges when expanded', (tester) async {
      SiteIcons.current = await _siteIconsWith(tester, ['dart.dev']);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StepsFoldLine(
              tally: StepTally(const [
                ToolCallItem(
                  kind: ToolKind.web,
                  tool: 'WebSearch',
                  target: 'dart',
                ),
                ToolCallItem(
                  kind: ToolKind.web,
                  tool: 'WebFetch',
                  target: 'https://dart.dev',
                ),
              ]),
              webIcons: [
                const FoldWebSearchIcon(),
                FoldWebSiteIcon(Uri.parse('https://dart.dev')),
              ],
              expanded: true,
              onToggle: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(StepWebIcons),
          matching: find.byType(Positioned),
        ),
        findsNothing,
      );
    });

    testWidgets('only requests favicons for the first max visible badges', (
      tester,
    ) async {
      final requested = <String>[];
      SiteIcons.current = SiteIcons(
        library: IconLibrary(),
        fetch: (site, _) async {
          requested.add(site.host);
          return null;
        },
      );

      final webIcons = <FoldWebIcon>[
        for (var i = 0; i < 10; i++)
          FoldWebSiteIcon(Uri.parse('https://site$i.example')),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: WorkFoldLine(
              worked: const Duration(seconds: 20),
              edits: (files: 0, added: 0, removed: 0),
              webIcons: webIcons,
              expanded: false,
              onToggle: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(requested, [
        'site0.example',
        'site1.example',
        'site2.example',
        'site3.example',
        'site4.example',
      ]);
      expect(find.text('+5'), findsOneWidget);
    });

    testWidgets(
      'paints badges at full opacity immediately when TickerMode is disabled or animations are off',
      (tester) async {
        SiteIcons.current = await _siteIconsWith(tester, ['dart.dev']);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: TickerMode(
              enabled: false,
              child: Scaffold(
                body: WorkFoldLine(
                  worked: const Duration(seconds: 20),
                  edits: (files: 0, added: 0, removed: 0),
                  webIcons: [
                    FoldWebSiteIcon(Uri.parse('https://dart.dev')),
                    const FoldWebSearchIcon(),
                  ],
                  expanded: false,
                  onToggle: () {},
                ),
              ),
            ),
          ),
        );
        // Single pump with TickerMode disabled (same as offscreen snapshot).
        await tester.pump();

        final fades = tester.widgetList<FadeTransition>(
          find.descendant(
            of: find.byType(StepWebIcons),
            matching: find.byType(FadeTransition),
          ),
        );
        expect(fades, hasLength(2));
        for (final fade in fades) {
          expect(fade.opacity.value, 1.0);
        }
        // AnimatedSwitcher is bypassed so updates cannot freeze at opacity 0.
        expect(
          find.descendant(
            of: find.byType(StepWebIcons),
            matching: find.byType(AnimatedSwitcher),
          ),
          findsNothing,
        );
      },
    );
  });
}
