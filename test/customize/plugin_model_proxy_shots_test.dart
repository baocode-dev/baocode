// Headless 2x PNG mock captures for #1883 plugin model-proxy authorization UI.
// Writes PNGs to $SHOTS when set.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/customize/plugin_model_proxy_ui.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _out = Platform.environment['SHOTS'];

bool _fontsLoaded = false;

Future<void> _loadFonts(WidgetTester tester) async {
  if (_fontsLoaded) return;
  await tester.runAsync(() async {
    Future<void> load(List<String> families, String path) async {
      final file = File(path);
      if (!file.existsSync()) return;
      final bytes = file.readAsBytesSync();
      for (final family in families) {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
      }
    }

    await load([
      'Roboto',
      '.SF UI Text',
      '.SF UI Display',
      '.AppleSystemUIFont',
      'FlutterTest',
      'Ahem',
    ], '/System/Library/Fonts/Hiragino Sans GB.ttc');
    await load(['Menlo'], '/System/Library/Fonts/Menlo.ttc');
    await load(
      ['MaterialIcons'],
      '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    final codicon = FontLoader('codicon')
      ..addFont(rootBundle.load('assets/codicons/codicon.ttf'));
    await codicon.load();
  });
  _fontsLoaded = true;
}

Future<void> _setTheme(WidgetTester tester, String themeName) async {
  final themes = WorkbenchThemeService.instance;
  await tester.runAsync(themes.initialize);
  await tester.runAsync(() => themes.setColorTheme(themeName));
  await _loadFonts(tester);
}

Future<void> _waitForSvgs(WidgetTester tester, BuildContext context) async {
  final pictures = tester.widgetList<SvgPicture>(find.byType(SvgPicture));
  await tester.runAsync(() async {
    for (final pic in pictures) {
      try {
        await vg.loadPicture(pic.bytesLoader, context);
      } on Object {
        // Leave rendering to widget.
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey key,
  String fileName, {
  double pixelRatio = 2,
}) async {
  if (_out == null) return;
  final context = key.currentContext!;
  await _waitForSvgs(tester, context);
  final boundary = context.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final layer = boundary.debugLayer! as OffsetLayer;
    final image = await layer.toImage(
      Offset.zero & boundary.size,
      pixelRatio: pixelRatio,
    );
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(_out!, fileName))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

const _sampleProviders = [
  PluginModelProxyProviderOption(
    id: 'openai',
    name: 'OpenAI',
    detail: 'OpenAI · 4 个模型',
    icon: Codicons.sparkle,
  ),
  PluginModelProxyProviderOption(
    id: 'deepseek',
    name: 'DeepSeek',
    detail: 'OpenAI Chat · 2 个模型',
    icon: Codicons.server,
  ),
  PluginModelProxyProviderOption(
    id: 'codex',
    name: 'ChatGPT',
    detail: 'Codex 账号池 · 2 个账号',
    icon: Codicons.account,
    isAccountPool: true,
  ),
  PluginModelProxyProviderOption(
    id: 'antigravity',
    name: 'Antigravity',
    detail: 'Antigravity 账号池 · 3 个账号',
    icon: Codicons.rocket,
    isAccountPool: true,
  ),
];

void main() {
  for (final (themeName, suffix) in [
    ('Bao Dark', 'dark'),
    ('Bao Light', 'light'),
  ]) {
    testWidgets('consent modal shot ($suffix)', (tester) async {
      await _setTheme(tester, themeName);
      tester.view.physicalSize = const Size(560, 420);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            backgroundColor: themeColors['editor.background'],
            body: RepaintBoundary(
              key: key,
              child: Container(
                color: themeColors['editor.background'],
                alignment: Alignment.center,
                child: const PluginModelProxyConsentModal(
                  pluginLabel: 'OpenCode',
                  providers: _sampleProviders,
                  initialSelected: {'openai', 'deepseek'},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('允许「OpenCode」使用应用模型？'), findsOneWidget);
      expect(find.text('允许所选 (2)'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      await _capture(tester, key, 'mock_1883_dialog_$suffix.png');
    });

    testWidgets('detail section shot ($suffix)', (tester) async {
      await _setTheme(tester, themeName);
      tester.view.physicalSize = const Size(640, 320);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            backgroundColor: themeColors['editor.background'],
            body: RepaintBoundary(
              key: key,
              child: Container(
                color: themeColors['editor.background'],
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 24,
                ),
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: PluginModelProxySection(
                    providers: _sampleProviders,
                    allowedProviderIds: const {'openai', 'deepseek'},
                    onToggleProvider: (_, _) {},
                    onRevokeAll: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('应用模型访问'), findsOneWidget);
      expect(find.text('撤销全部'), findsOneWidget);
      await _capture(tester, key, 'mock_1883_detail_$suffix.png');
    });
  }
}
