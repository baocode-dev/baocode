// Offscreen real-font screenshots for Antigravity quota in the context usage
// panel and model settings (including the "我们怎么查询的用量？" hover).
// Written to $AGY_QUOTA_SHOTS when set; skipped otherwise.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/panels/context_usage_panel.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/kernel/acp/acp_connection.dart';
import 'package:baocode/kernel/antigravity/agy_runtime.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/settings/pages/agy_settings.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

final _out = Platform.environment['AGY_QUOTA_SHOTS'];

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    const monoPath = '/System/Library/Fonts/SFNSMono.ttf';
    const materialIconsPath =
        '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    for (final (family, path) in [
      ('Roboto', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      ('.SF UI Text', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf'),
      (Codicons.fontFamily, 'assets/codicons/codicon.ttf'),
      ('MaterialIcons', materialIconsPath),
      (AppFonts.mono, monoPath),
      ('Monaco', '/System/Library/Fonts/Monaco.ttf'),
    ]) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
    }
  });
}

AgyQuota _sampleQuota() {
  final now = DateTime.now();
  return AgyQuota(
    fetchedAt: now.subtract(const Duration(minutes: 2)),
    groups: [
      AgyQuotaGroup(
        name: 'Gemini Models',
        description: 'Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Argon, Gemini 3.8 Flash',
        buckets: [
          AgyQuotaBucket(
            id: 'gemini-5h',
            window: '5h',
            name: 'Five Hour Limit Remaining',
            remainingFraction: 0.85,
            resetTime: now.add(const Duration(hours: 4, minutes: 55)),
          ),
          AgyQuotaBucket(
            id: 'gemini-weekly',
            window: 'weekly',
            name: 'Weekly Limit Remaining',
            remainingFraction: 0.64,
            resetTime: now.add(const Duration(days: 3, hours: 7)),
          ),
        ],
      ),
      AgyQuotaGroup(
        name: 'Claude and GPT models',
        description: 'Models within this group: Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B',
        buckets: [
          AgyQuotaBucket(
            id: '3p-5h',
            window: '5h',
            name: 'Five Hour Limit Remaining',
            remainingFraction: 0.99,
            resetTime: now.add(const Duration(hours: 4, minutes: 53)),
          ),
          AgyQuotaBucket(
            id: '3p-weekly',
            window: 'weekly',
            name: 'Weekly Limit Remaining',
            remainingFraction: 0.92,
            resetTime: now.add(const Duration(days: 6, hours: 22)),
          ),
        ],
      ),
    ],
  );
}

class _ShotRuntime implements AgyRuntime {
  _ShotRuntime(this._quota);

  final AgyQuota _quota;

  static const _models = [
    AgyModel('gemini-4-neon', 'Gemini 4 Neon', efforts: ['low', 'high']),
    AgyModel('gemini-4-carbon', 'Gemini 4 Carbon', efforts: ['low', 'high']),
    AgyModel('gemini-3.8-flash', 'Gemini 3.8 Flash'),
    AgyModel('claude-opus-5-5', 'Claude Opus 5.5'),
    AgyModel('claude-sonnet-5-5', 'Claude Sonnet 5.5'),
  ];

  @override
  Future<String?> version() async => '1.5.20';
  @override
  Future<String> latestVersion() async => '1.5.20';
  @override
  Future<void> install({void Function(double progress)? onProgress}) async {}
  @override
  Future<AcpTransport> start(String cwd) => throw UnimplementedError();
  @override
  void warm() {}
  @override
  Future<List<AgyModel>> models({bool refresh = false}) async => _models;
  @override
  List<AgyModel>? get cachedModels => _models;
  @override
  String? get signedInAccount => 'leokun@gmail.com';
  @override
  AgyQuota? get cachedQuota => _quota;
  @override
  Future<AgyQuota> quota({bool refresh = false}) async => _quota;
  @override
  Future<void> signIn({Future<void>? cancel}) async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<void> deleteSession(String sessionId) async {}
  @override
  Future<void> stopAll() async {}
}

Future<void> _shootApp(
  WidgetTester tester,
  Widget child,
  String name,
  Size size, {
  Future<void> Function()? then,
}) async {
  tester.view.physicalSize = Size(size.width * 2, size.height * 2);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.reset);

  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: ColoredBox(
          color: themeColors['editor.background'],
          child: Material(color: Colors.transparent, child: child),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (then != null) {
    await then();
    await tester.pump(const Duration(milliseconds: 200));
  }

  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(() => boundary.toImage(pixelRatio: 2.0));
  final bytes = await tester.runAsync(
    () => image!.toByteData(format: ui.ImageByteFormat.png),
  );
  image!.dispose();
  final dir = Directory(_out!)..createSync(recursive: true);
  File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
}

void main() {
  testWidgets('context usage panel with Antigravity quota', (tester) async {
    await _loadFonts(tester);
    final quota = _sampleQuota();
    final usage = const ContextUsage(
      window: 1000000,
      used: 86100,
      segments: [
        ContextSegment('System prompt', 42200),
        ContextSegment('Memory files', 3700),
        ContextSegment('Skills', 1300),
        ContextSegment('Messages', 39000),
      ],
    );
    await _shootApp(
      tester,
      Padding(
        padding: const EdgeInsets.all(20),
        child: Align(
          alignment: Alignment.topCenter,
          child: ContextUsagePanel(
            usage: usage,
            stats: UsageStats(limits: ClaudeCodeKernel.agyQuotaToLimits(quota)),
            onRefreshUsage: () {},
            onClose: () {},
          ),
        ),
      ),
      'context_usage_panel_agy',
      const Size(780, 290),
    );
  }, skip: _out == null);

  testWidgets('model settings Antigravity quota and hover explanation', (
    tester,
  ) async {
    await _loadFonts(tester);
    final runtime = _ShotRuntime(_sampleQuota());
    await _shootApp(
      tester,
      Padding(
        padding: const EdgeInsets.all(24),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: AgySettingsGroup(runtime: runtime, onModels: (_) {}),
          ),
        ),
      ),
      'agy_settings_quota',
      const Size(740, 520),
    );

    await _shootApp(
      tester,
      Padding(
        padding: const EdgeInsets.all(24),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: AgySettingsGroup(runtime: runtime, onModels: (_) {}),
          ),
        ),
      ),
      'agy_settings_quota_hover',
      const Size(740, 580),
      then: () async {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.text('我们怎么查询的用量？')));
        await tester.pump(ideHoverDelay + const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 200));
      },
    );
  }, skip: _out == null);
}
