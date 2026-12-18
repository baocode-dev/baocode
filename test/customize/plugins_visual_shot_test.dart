// Visual QA assertions and offscreen PNG captures for Plugins UI.
// Runs clean assertions with no $SHOTS; writes PNGs to $SHOTS when set.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/session_model_picker.dart';
import 'package:baocode/chat/floating/floating_registry.dart';
import 'package:baocode/customize/agent_plugins_pane.dart';
import 'package:baocode/customize/customization_store.dart';
import 'package:baocode/customize/customizations.dart';
import 'package:baocode/customize/customize_opener.dart';
import 'package:baocode/customize/plugins_view.dart';
import 'package:baocode/icons/brand_logos.dart' show BrandLogo;
import 'package:baocode/ide/ide_button.dart';
import 'package:baocode/ide/ide_hover.dart';
import 'package:baocode/ide/ide_input.dart';
import 'package:baocode/ide/ide_switch.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/kernel/plugins/plugin_runtime_assets_io.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/models/model_provider.dart' show builtinProviderId;
import 'package:baocode/settings/settings_dialog.dart' show SettingsOpener;
import 'package:baocode/sidebar/sidebar.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/code_font.dart';
import 'package:baocode/theme/workbench_theme.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _out = Platform.environment['SHOTS'];

final _repoRoot = Directory.current.path;
final _hostDir = p.join(_repoRoot, 'assets', 'kernel_host');
final _pluginsSourceDir = p.join(_repoRoot, 'kernels', 'plugins');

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
  if (_out != null) {
    await _loadFonts(tester);
    CodeFont.families.value = ['Menlo', 'Roboto'];
  }
}

/// Pre-decodes raster [FileImage] entries into [PaintingBinding.imageCache]
/// inside a real async zone before widgets mount, avoiding `FakeAsync` stalls
/// when `Image.file` starts decoding inside `pumpWidget`.
Future<void> _primeRasterIconFiles(
  WidgetTester tester,
  Iterable<String> paths,
) async {
  if (_out == null) return;
  await tester.runAsync(() async {
    final seen = <String>{};
    for (final rawPath in paths) {
      final file = File(rawPath);
      if (!file.existsSync()) continue;
      final candidates = {rawPath, file.resolveSymbolicLinksSync()};
      for (final path in candidates) {
        if (!seen.add(path)) continue;
        final f = File(path);
        final provider = FileImage(f);
        final key = await provider.obtainKey(ImageConfiguration.empty);
        if (PaintingBinding.instance.imageCache.containsKey(key)) continue;
        final bytes = await f.readAsBytes();
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        codec.dispose();
        PaintingBinding.instance.imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: frame.image)),
          ),
        );
      }
    }
  });
}

/// Ensures every [SvgPicture] and raster [Image] currently mounted has finished
/// loading/decoding before capturing an offscreen PNG.
Future<void> _waitForSvgs(WidgetTester tester, BuildContext context) async {
  final pictures = tester.widgetList<SvgPicture>(find.byType(SvgPicture));
  final images = tester.widgetList<Image>(find.byType(Image));
  await tester.runAsync(() async {
    for (final pic in pictures) {
      try {
        await vg.loadPicture(pic.bytesLoader, context);
      } on Object {
        // Leave rendering to the widget; any error shows up during visual check.
      }
    }
    for (final img in images) {
      if (img.image is FileImage) {
        final f = (img.image as FileImage).file;
        expect(f.existsSync(), isTrue, reason: 'Missing image file: ${f.path}');
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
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

List<FlutterErrorDetails> _captureFlutterErrors() {
  final errors = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  addTearDown(() => FlutterError.onError = previous);
  return errors;
}

void _expectNoErrors(WidgetTester tester, List<FlutterErrorDetails> errors) {
  expect(tester.takeException(), isNull);
  expect(
    errors,
    isEmpty,
    reason: errors.map((e) => e.exceptionAsString()).join('\n---\n'),
  );
}

void _expectNoForbiddenTerms(WidgetTester tester) {
  final forbidden = RegExp(
    r'\bbun\b|内核|--ignore-scripts',
    caseSensitive: false,
  );
  for (final widget in tester.allWidgets) {
    final texts = <String?>[];
    if (widget is Text) {
      texts.add(widget.data);
      texts.add(widget.textSpan?.toPlainText());
    } else if (widget is SelectableText) {
      texts.add(widget.data);
      texts.add(widget.textSpan?.toPlainText());
    } else if (widget is RichText) {
      texts.add(widget.text.toPlainText());
    } else if (widget is IdeHover) {
      texts.add(widget.message);
    } else if (widget is IdeInputBox) {
      texts.add(widget.placeholder);
      texts.add(widget.semanticsLabel);
      texts.add(widget.validation?.message);
    } else if (widget is IdeButton) {
      texts.add(widget.label);
    } else if (widget is IdeSwitch) {
      texts.add(widget.semanticLabel);
    }
    for (final text in texts) {
      if (text == null) continue;
      expect(
        forbidden.hasMatch(text),
        isFalse,
        reason: 'Forbidden text in ${widget.runtimeType}: "$text"',
      );
    }
  }
}

class _ShotBunRuntime extends BunRuntime {
  @override
  BunInstall? get current => null;
  @override
  bool get downloading => false;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  String? configuredPath;
  @override
  Future<BunInstall?> detect() async => null;
  @override
  Future<BunInstall> ensureInstalled({
    void Function(double progress)? onProgress,
  }) => Future.error(StateError('unused'));
  @override
  Future<BunInstall> download({void Function(double progress)? onProgress}) =>
      Future.error(StateError('unused'));
}

class _ShotPluginManager extends KernelPluginManager {
  _ShotPluginManager({
    required this.installed,
    required this.catalog,
    required this.catalogIconDir,
    required this.installDirs,
    this.cliProbes = const {},
    Map<String, Map<String, Object?>> configs = const {},
    this.healthCheck,
    Set<String> loaded = const {},
    Map<String, PluginStatusPanel> statuses = const {},
    Map<String, PluginQuotaSnapshot> quotas = const {},
  }) : _configs = {
         for (final entry in configs.entries) entry.key: Map.of(entry.value),
       },
       _loaded = Set.of(loaded),
       _statuses = Map.of(statuses),
       _quotas = Map.of(quotas);

  @override
  final BunRuntime bun = _ShotBunRuntime();
  @override
  final List<InstalledPluginRecord> installed;
  @override
  final List<CatalogEntry> catalog;
  @override
  final String? catalogIconDir;
  @override
  final Map<String, PluginCliProbe> cliProbes;

  final Map<String, String> installDirs;
  final Map<String, Map<String, Object?>> _configs;
  final Set<String> _loaded;
  final Map<String, PluginStatusPanel> _statuses;
  final Map<String, PluginQuotaSnapshot> _quotas;
  final ChangeNotifier _quotaNotifier = ChangeNotifier();
  final Future<PluginHealthCheck> Function(String id)? healthCheck;

  @override
  void dispose() {
    _quotaNotifier.dispose();
    super.dispose();
  }

  @override
  Listenable get quotaChanges => _quotaNotifier;
  @override
  PluginStatusPanel? statusOf(String id, {String? host}) => _statuses[id];
  @override
  PluginQuotaSnapshot? quotaOf(String id, {String? host}) => _quotas[id];
  @override
  Future<PluginStatusPanel?> refreshPluginStatus(
    String id, {
    bool refresh = false,
    String? host,
  }) async => _statuses[id];

  @override
  bool get initialized => true;
  @override
  bool hasLoadedModels(String pluginId, {String? host}) =>
      _loaded.contains(pluginId);
  @override
  Future<void> refreshPluginModels(String pluginId, {String? cwd}) async {}
  @override
  String? installDirOf(String id) => installDirs[id];
  @override
  Future<void> initialize() async {}
  @override
  Future<InstalledPluginRecord> install(
    PluginSource source, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<InstalledPluginRecord> update(
    String id, {
    void Function(String stage, double? progress)? onProgress,
  }) => throw UnimplementedError();
  @override
  Future<void> uninstall(String id, {bool deleteData = false}) async {}
  @override
  Future<void> setEnabled(String id, bool enabled) async {}
  @override
  Future<void> reload(String id) async {}
  @override
  Map<String, Object?> configOf(String id) =>
      Map<String, Object?>.of(_configs[id] ?? const {});
  @override
  Future<Map<String, String>> secretsOf(String id) async => const {};
  @override
  Future<void> updateConfig(String id, Map<String, Object?> values) async {}
  @override
  Future<PluginHealthCheck> checkHealth(String id) async =>
      await healthCheck?.call(id) ??
      const PluginHealthCheck(status: KernelHealthStatus.ready);
  @override
  Future<void> probeClis() async {}
  @override
  Future<String> readLogs(String id) async => '';
  @override
  Future<void> disposeAll() async {}
}

class _ShotCustomizationStore implements CustomizationStore {
  const _ShotCustomizationStore(this.extensions);

  final List<Customization> extensions;

  @override
  bool get isLocal => true;
  @override
  bool get supported => true;
  @override
  String? get configDir => '/c';
  @override
  String? get homeDir => '/h';
  @override
  p.Context get paths => p.context;
  @override
  Future<String> config() async => '/c';
  @override
  Future<String?> home() async => '/h';
  @override
  Future<List<Customization>> list(
    CustomizationKind kind, {
    String? project,
  }) async => kind == CustomizationKind.plugins ? extensions : const [];
  @override
  Future<String> read(String path) async => '{}';
  @override
  Future<bool> exists(String path) async => true;
  @override
  Future<String?> configFile(
    CustomizationKind kind,
    CustomizationScope scope, {
    String? project,
  }) async => null;
  @override
  Future<String?> commandFile(String name, {String? project}) async => null;
  @override
  Future<void> write(String path, String text) async {}
  @override
  Future<String> create(
    CustomizationKind kind,
    CustomizationScope scope,
    String name, {
    String? project,
  }) async => '/c/item';
  @override
  Future<void> delete(Customization item) async {}
}

InstalledPluginRecord _loadRealRecord(String id) {
  final dir = p.join(_pluginsSourceDir, id);
  final raw =
      jsonDecode(File(p.join(dir, 'package.json')).readAsStringSync()) as Map;
  final manifest = KernelPluginManifest.parse(
    raw,
    packageDir: dir,
    fileExists: (path) => File(path).existsSync(),
  );
  return InstalledPluginRecord(
    id: manifest.id,
    name: manifest.name,
    version: manifest.version,
    source: 'bundled:$id',
    enabled: true,
    installedAt: DateTime.utc(2026, 6, 1),
    manifest: manifest,
  );
}

Future<({List<CatalogEntry> catalog, String iconDir, Directory temp})>
_loadRealCatalog() async {
  final temp = Directory.systemTemp.createTempSync('plg-shot-icons-');
  final assets = IoPluginRuntimeAssets(
    kernelsDir: temp.path,
    hostDirOverride: _hostDir,
  );
  final catalog = await assets.loadCatalog();
  final iconDir = (await assets.ensureCatalogIcons())!;
  return (catalog: catalog, iconDir: iconDir, temp: temp);
}

class _FakeModelSetting implements ModelSetting {
  _FakeModelSetting(this.optionsByModel, {this.selectedByModel = const {}});

  final Map<String, List<KernelOption>> optionsByModel;
  final Map<String, String> selectedByModel;

  @override
  List<KernelOption> optionsFor(String model) =>
      optionsByModel[model] ?? const [];
  @override
  String? get selected => null;
  @override
  String? selectedFor(String model) => selectedByModel[model];
  @override
  void select(String model, String id) {}
  @override
  bool get toggle => false;
}

class _FakeKernel
    with KernelEventSource
    implements AgentKernel, SelectsModel, SelectsEffort {
  _FakeKernel(
    this.descriptor,
    List<KernelOption> options, {
    String? selected,
    Map<String, List<KernelOption>> effortOptions = const {},
    Map<String, String> selectedEffort = const {},
  }) : _effort = _FakeModelSetting(
         effortOptions,
         selectedByModel: selectedEffort,
       ) {
    model = LocalChoice(options, selected: selected, onChanged: (_) {});
  }

  final _FakeModelSetting _effort;

  @override
  final KernelDescriptor descriptor;
  @override
  late final LocalChoice model;
  @override
  ModelSetting get effort => _effort;
  @override
  KernelHealth get health => KernelHealth.ready;
  @override
  String? get sessionId => null;
  @override
  Future<void> get stopped => Future.value();
  @override
  void send(KernelTurn turn) {}
  @override
  void answer(String requestId, InteractionAnswer answer) {}
  @override
  void cancel() {}
  @override
  void restart() {}
  @override
  void prepare() {}
  @override
  void release() {}
  @override
  void dispose() => closeEvents();
}

Future<GlobalKey> _pumpApp(
  WidgetTester tester, {
  required Size size,
  required Widget home,
  Locale locale = const Locale('zh'),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final key = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => RepaintBoundary(
        key: key,
        child: _out != null
            ? DefaultTextStyle.merge(
                style: const TextStyle(fontFamily: 'Roboto'),
                child: child!,
              )
            : child!,
      ),
      home: home,
    ),
  );
  await tester.pump();
  return key;
}

_ShotPluginManager _buildPluginsViewManager(
  List<CatalogEntry> catalog,
  String iconDir,
) {
  final installedIds = ['codex', 'gemini', 'auggie'];
  return _ShotPluginManager(
    installed: [for (final id in installedIds) _loadRealRecord(id)],
    catalog: catalog,
    catalogIconDir: iconDir,
    installDirs: {
      for (final id in installedIds) id: p.join(_pluginsSourceDir, id),
    },
    cliProbes: const {
      'codex': PluginCliProbe(
        binary: 'codex',
        available: true,
        executable: '/usr/local/bin/codex',
      ),
      'gemini': PluginCliProbe(binary: 'gemini', available: false),
      'auggie': PluginCliProbe(
        binary: 'auggie',
        available: true,
        executable: '/usr/local/bin/auggie',
      ),
      'amp': PluginCliProbe(
        binary: 'amp',
        available: true,
        executable: '/usr/local/bin/amp',
      ),
      'droid': PluginCliProbe(
        binary: 'droid',
        available: true,
        executable: '/Users/leokun/.local/bin/droid',
      ),
    },
    configs: const {
      'codex': {
        'binaryPath': '/usr/local/bin/codex',
        'sandboxMode': 'workspace-write',
        'approvalPolicy': 'on-request',
      },
    },
    healthCheck: (id) async => PluginHealthCheck(
      status: KernelHealthStatus.ready,
      version: id == 'codex' ? 'codex-cli 0.145.0' : '0.12.0',
      message: 'CLI ready',
    ),
  );
}

Future<void> _shootPluginsView(
  WidgetTester tester, {
  required String themeName,
  required String fileName,
  required List<CatalogEntry> catalog,
  required String iconDir,
}) async {
  final errors = _captureFlutterErrors();
  await _setTheme(tester, themeName);
  await _primeRasterIconFiles(tester, [
    p.join(iconDir, 'antigravity.png'),
    p.join(_pluginsSourceDir, 'antigravity', 'icon.png'),
  ]);
  final manager = _buildPluginsViewManager(catalog, iconDir);
  addTearDown(manager.dispose);

  const extension = Customization(
    kind: CustomizationKind.plugins,
    scope: CustomizationScope.plugin,
    name: 'context7',
    description: '实时检索最新开源库文档与代码示例',
    path: '/c/plugins/context7',
    editable: false,
    enabled: true,
    detail: '{"name":"context7","version":"1.2.0"}',
  );
  final key = await _pumpApp(
    tester,
    size: const Size(1280, 820),
    home: Scaffold(
      backgroundColor: AppColors.conversationSurface,
      body: PluginsView(
        store: const _ShotCustomizationStore([extension]),
        manager: manager,
        showTitleBar: false,
        island: AppColors.conversationSurface,
        onClose: () {},
        onCreateWithChat: () {},
      ),
    ),
  );
  await tester.pumpAndSettle();

  expect(find.text('Codex'), findsWidgets);
  expect(find.text('Gemini CLI'), findsWidgets);
  expect(find.text('Auggie'), findsWidgets);
  expect(find.text('context7'), findsOneWidget);
  expect(find.text('在对话中创建'), findsOneWidget);
  expect(find.text('安装插件'), findsOneWidget);
  _expectNoForbiddenTerms(tester);
  _expectNoErrors(tester, errors);
  await _capture(tester, key, fileName);

  // Open Codex detail and verify config form labels and enum values are
  // localized in Chinese.
  await tester.tap(find.byKey(const ValueKey('installed-row:codex')));
  await tester.pumpAndSettle();
  expect(find.text('CLI 路径'), findsOneWidget);
  expect(find.text('沙箱模式'), findsOneWidget);
  expect(find.text('仅工作区可写'), findsOneWidget);
  expect(find.text('审批策略'), findsOneWidget);
  expect(find.text('按需询问'), findsOneWidget);
  expect(find.text('额外参数'), findsOneWidget);
  for (final rawEnglish in const [
    'CLI path',
    'Sandbox mode',
    'Workspace write',
    'workspace-write',
    'Approval policy',
    'On request',
    'on-request',
    'Extra arguments',
  ]) {
    expect(
      find.text(rawEnglish),
      findsNothing,
      reason: 'Untranslated Codex config label/value in zh view: $rawEnglish',
    );
  }
  _expectNoForbiddenTerms(tester);
  _expectNoErrors(tester, errors);
}

Future<void> _shootModelPicker(
  WidgetTester tester, {
  required String themeName,
  required String fileName,
  required List<CatalogEntry> catalog,
  required String iconDir,
}) async {
  final errors = _captureFlutterErrors();
  await _setTheme(tester, themeName);
  await _primeRasterIconFiles(tester, [
    p.join(iconDir, 'antigravity.png'),
    p.join(_pluginsSourceDir, 'antigravity', 'icon.png'),
  ]);

  const railIds = [
    'codex',
    'antigravity',
    'gemini',
    'opencode',
    'copilot',
    'cursor',
    'kimi',
  ];
  final manager = _ShotPluginManager(
    installed: [for (final id in railIds) _loadRealRecord(id)],
    catalog: catalog,
    catalogIconDir: iconDir,
    installDirs: {for (final id in railIds) id: p.join(_pluginsSourceDir, id)},
    loaded: Set.of(railIds),
  );
  final prev = KernelPluginManager.current;
  KernelPluginManager.current = manager;
  addTearDown(() {
    KernelPluginManager.current = prev;
    manager.dispose();
  });

  const builtinGroup = KernelOptionGroup(builtinProviderId, 'Built-in Core');
  const codexGroup = KernelOptionGroup('plugin:codex', 'Codex');
  const antigravityGroup = KernelOptionGroup(
    'plugin:antigravity',
    'Antigravity',
  );
  const geminiGroup = KernelOptionGroup('plugin:gemini', 'Gemini CLI');
  const opencodeGroup = KernelOptionGroup('plugin:opencode', 'OpenCode');
  const copilotGroup = KernelOptionGroup('plugin:copilot', 'GitHub Copilot');
  const cursorGroup = KernelOptionGroup('plugin:cursor', 'Cursor Agent');
  const kimiGroup = KernelOptionGroup('plugin:kimi', 'Kimi CLI');

  Widget openaiIcon(double size, Color color) =>
      BrandLogo('openai', size: size, color: color);

  final options = <KernelOption>[
    const KernelOption(
      'claude-opus-4-6',
      'Claude Opus 4.6',
      Icons.auto_awesome_rounded,
      '最强推理与复杂架构',
      group: builtinGroup,
    ),
    const KernelOption(
      'claude-sonnet-4-6',
      'Claude Sonnet 4.6',
      Icons.auto_awesome_rounded,
      '日常开发首选',
      group: builtinGroup,
    ),
    const KernelOption(
      'claude-haiku-4-5',
      'Claude Haiku 4.5',
      Icons.bolt_rounded,
      '极速轻量',
      group: builtinGroup,
    ),
    KernelOption(
      pluginModelRef('codex', 'gpt-5.3-codex'),
      'gpt-5.3-codex',
      Icons.hub_outlined,
      '最新旗舰编程模型',
      iconBuilder: openaiIcon,
      group: codexGroup,
    ),
    KernelOption(
      pluginModelRef('codex', 'gpt-5.2-codex'),
      'gpt-5.2-codex',
      Icons.hub_outlined,
      '均衡稳定',
      iconBuilder: openaiIcon,
      group: codexGroup,
    ),
    KernelOption(
      pluginModelRef('codex', 'o4-mini'),
      'o4-mini',
      Icons.hub_outlined,
      '快速推理',
      iconBuilder: openaiIcon,
      group: codexGroup,
    ),
    KernelOption(
      pluginModelRef('antigravity', 'gemini-3-pro'),
      'Gemini 3 Pro',
      Icons.hub_outlined,
      '官方 Antigravity ACP 旗舰',
      group: antigravityGroup,
    ),
    KernelOption(
      pluginModelRef('gemini', 'gemini-2.5-pro'),
      'gemini-2.5-pro',
      Icons.hub_outlined,
      '',
      group: geminiGroup,
    ),
    KernelOption(
      pluginModelRef('opencode', 'default'),
      'OpenCode',
      Icons.hub_outlined,
      '',
      group: opencodeGroup,
    ),
    KernelOption(
      pluginModelRef('copilot', 'default'),
      'GitHub Copilot',
      Icons.hub_outlined,
      '',
      group: copilotGroup,
    ),
    KernelOption(
      pluginModelRef('cursor', 'default'),
      'Cursor Agent',
      Icons.hub_outlined,
      '',
      group: cursorGroup,
    ),
    KernelOption(
      pluginModelRef('kimi', 'kimi-k2.5'),
      'kimi-k2.5',
      Icons.hub_outlined,
      '',
      group: kimiGroup,
    ),
  ];

  const efforts = [
    KernelOption('low', 'Low', Icons.speed_rounded, ''),
    KernelOption('medium', 'Medium', Icons.speed_rounded, ''),
    KernelOption('high', 'High', Icons.speed_rounded, ''),
  ];

  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => _FakeKernel(
      descriptor,
      options,
      selected: pluginModelRef('codex', 'gpt-5.3-codex'),
      effortOptions: {
        pluginModelRef('codex', 'gpt-5.3-codex'): efforts,
        pluginModelRef('codex', 'gpt-5.2-codex'): efforts,
      },
      selectedEffort: {pluginModelRef('codex', 'gpt-5.3-codex'): 'high'},
    ),
  );
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: const KernelContext(cwd: '/tmp/project'),
    historyCount: 0,
  );
  addTearDown(session.dispose);
  final focus = FocusNode();
  addTearDown(focus.dispose);

  final key = await _pumpApp(
    tester,
    size: const Size(960, 640),
    home: SettingsOpener(
      open: (_) {},
      child: CustomizeOpener(
        open: (_, {pluginId}) {},
        child: Scaffold(
          backgroundColor: AppColors.conversationSurface,
          body: Stack(
            children: [
              Positioned(
                left: 420,
                bottom: 80,
                child: Focus(
                  focusNode: focus,
                  onKeyEvent: (_, event) =>
                      FloatingRegistry.handleKey(event) ??
                      KeyEventResult.ignored,
                  child: ListenableBuilder(
                    listenable: session,
                    builder: (context, _) =>
                        SessionModelPicker(session: session, focusNode: focus),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  await tester.tap(find.byType(SessionModelPicker));
  await tester.pumpAndSettle();

  expect(find.text('Claude Code'), findsOneWidget);
  expect(find.text('Codex'), findsWidgets);
  expect(find.text('Antigravity'), findsOneWidget);
  expect(find.text('Gemini CLI'), findsOneWidget);
  expect(find.text('OpenCode'), findsOneWidget);
  expect(find.text('GitHub Copilot'), findsOneWidget);
  expect(find.text('Cursor Agent'), findsOneWidget);
  expect(find.text('Kimi CLI'), findsOneWidget);
  expect(find.text('gpt-5.3-codex'), findsOneWidget);
  expect(
    tester.getCenter(find.text('Codex').first).dx,
    lessThan(tester.getCenter(find.text('gpt-5.3-codex')).dx),
  );
  _expectNoForbiddenTerms(tester);
  _expectNoErrors(tester, errors);
  await _capture(tester, key, fileName);
}

void main() {
  late List<CatalogEntry> catalog;
  late String iconDir;
  late Directory iconTemp;

  setUpAll(() async {
    final loaded = await _loadRealCatalog();
    catalog = loaded.catalog;
    iconDir = loaded.iconDir;
    iconTemp = loaded.temp;
  });

  tearDownAll(() {
    if (iconTemp.existsSync()) iconTemp.deleteSync(recursive: true);
  });

  testWidgets(
    '01 sidebar dark: Plugins is first above Search, Customize, Stash',
    (tester) async {
      final errors = _captureFlutterErrors();
      await _setTheme(tester, 'Bao Dark');
      final workspace = Workspace.mock();

      final key = await _pumpApp(
        tester,
        size: const Size(320, 720),
        home: Scaffold(
          backgroundColor: AppColors.sidebarSurface,
          body: Sidebar(
            workspace: workspace,
            onCollapse: () {},
            onPlugins: () {},
            pluginsOpen: true,
            onSearch: () {},
            onCustomize: () {},
            onStash: () {},
            onOpenSettings: () {},
            onOpenFolder: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(const Locale('zh'));
      final pluginsY = tester.getCenter(find.text(l10n.sidebarPlugins)).dy;
      final searchY = tester.getCenter(find.text(l10n.sidebarSearch)).dy;
      final customizeY = tester.getCenter(find.text(l10n.sidebarCustomize)).dy;
      final stashY = tester.getCenter(find.text(l10n.stashTitle)).dy;
      expect(pluginsY, lessThan(searchY));
      expect(searchY, lessThan(customizeY));
      expect(customizeY, lessThan(stashY));
      _expectNoErrors(tester, errors);
      await _capture(tester, key, '01_sidebar_plugins_dark.png');
    },
  );

  testWidgets('02 plugins view dark (zh) with real colorful SVGs', (
    tester,
  ) async {
    await _shootPluginsView(
      tester,
      themeName: 'Bao Dark',
      fileName: '02_plugins_view_dark.png',
      catalog: catalog,
      iconDir: iconDir,
    );
  });

  testWidgets('03 plugins view light (zh) with real colorful SVGs', (
    tester,
  ) async {
    await _shootPluginsView(
      tester,
      themeName: 'Bao Light',
      fileName: '03_plugins_view_light.png',
      catalog: catalog,
      iconDir: iconDir,
    );
  });

  testWidgets('04 install modal dark (zh) with third-party GitHub trust gate', (
    tester,
  ) async {
    final errors = _captureFlutterErrors();
    await _setTheme(tester, 'Bao Dark');
    await _primeRasterIconFiles(tester, [
      p.join(iconDir, 'antigravity.png'),
      p.join(_pluginsSourceDir, 'antigravity', 'icon.png'),
    ]);
    final manager = _buildPluginsViewManager(catalog, iconDir);
    addTearDown(manager.dispose);

    final key = await _pumpApp(
      tester,
      size: const Size(1000, 720),
      home: Scaffold(
        backgroundColor: AppColors.conversationSurface,
        body: PluginsView(
          store: const _ShotCustomizationStore([]),
          manager: manager,
          showTitleBar: false,
          island: AppColors.conversationSurface,
          onClose: () {},
          onCreateWithChat: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('安装插件').first);
    await tester.pumpAndSettle();

    final paneState = tester.state<AgentPluginsPaneState>(
      find.byType(AgentPluginsPane),
    );
    expect(paneState, isNotNull);

    final sourceField = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is IdeInputBox && w.semanticsLabel == '插件来源',
      ),
      matching: find.byType(TextField),
    );
    await tester.enterText(
      sourceField,
      'https://github.com/acme/custom-agent-plugin',
    );
    await tester.pumpAndSettle();

    expect(find.text('我信任此来源'), findsOneWidget);
    expect(find.text('信任并安装'), findsOneWidget);
    _expectNoForbiddenTerms(tester);
    _expectNoErrors(tester, errors);
    await _capture(tester, key, '04_install_dialog_dark.png');
  });

  testWidgets('05 model picker dual dark (zh)', (tester) async {
    await _shootModelPicker(
      tester,
      themeName: 'Bao Dark',
      fileName: '05_model_picker_dual_dark.png',
      catalog: catalog,
      iconDir: iconDir,
    );
  });

  testWidgets('06 model picker dual light (zh)', (tester) async {
    await _shootModelPicker(
      tester,
      themeName: 'Bao Light',
      fileName: '06_model_picker_dual_light.png',
      catalog: catalog,
      iconDir: iconDir,
    );
  });

  testWidgets('07 all 19 icons grid on dark and light halves', (tester) async {
    final errors = _captureFlutterErrors();
    await _setTheme(tester, 'Bao Dark');
    await _primeRasterIconFiles(tester, [
      p.join(iconDir, 'antigravity.png'),
      p.join(_pluginsSourceDir, 'antigravity', 'icon.png'),
    ]);

    final manager = _ShotPluginManager(
      installed: const [],
      catalog: catalog,
      catalogIconDir: iconDir,
      installDirs: const {},
    );
    addTearDown(manager.dispose);

    Widget buildHalf({
      required String title,
      required Color background,
      required Color tileColor,
      required Color tileBorder,
      required Color foreground,
    }) {
      return Expanded(
        child: Container(
          color: background,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: foreground,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: GridView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 12,
                    mainAxisExtent: 80,
                  ),
                  itemCount: catalog.length,
                  itemBuilder: (context, index) {
                    final entry = catalog[index];
                    final builder = manager.catalogIconOf(entry);
                    expect(
                      builder,
                      isNotNull,
                      reason: 'Missing icon for ${entry.id}',
                    );
                    final iconSpec = entry.icon;
                    final hasDark =
                        iconSpec is FilePluginIcon &&
                        iconSpec.darkRelativePath != null;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: tileColor,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: tileBorder, width: 0.75),
                          ),
                          alignment: Alignment.center,
                          child: builder!(24, foreground),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          hasDark ? '${entry.id} (D)' : entry.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: foreground.withValues(alpha: 0.88),
                            fontSize: 11,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    final key = await _pumpApp(
      tester,
      size: const Size(1080, 780),
      locale: const Locale('en'),
      home: Scaffold(
        body: Row(
          children: [
            buildHalf(
              title: 'Dark (#1E1E1E) — 19 Official Icons',
              background: const Color(0xFF1E1E1E),
              tileColor: const Color(0xFF2B2B2B),
              tileBorder: const Color(0xFF3E3E42),
              foreground: Colors.white,
            ),
            buildHalf(
              title: 'Light (#FFFFFF) — 19 Official Icons',
              background: const Color(0xFFFFFFFF),
              tileColor: const Color(0xFFF4F4F5),
              tileBorder: const Color(0xFFE4E4E7),
              foreground: const Color(0xFF18181B),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(catalog, hasLength(19));
    // Verify every icon label (including row 7) sits cleanly inside the 780px viewport.
    for (final entry in catalog) {
      final hasDark =
          entry.icon is FilePluginIcon &&
          (entry.icon! as FilePluginIcon).darkRelativePath != null;
      final label = hasDark ? '${entry.id} (D)' : entry.id;
      final rects = [
        tester.getRect(find.text(label).first),
        tester.getRect(find.text(label).last),
      ];
      for (final rect in rects) {
        expect(
          rect.bottom,
          lessThanOrEqualTo(772),
          reason: '$label label clipped at bottom (${rect.bottom})',
        );
      }
    }
    _expectNoErrors(tester, errors);
    await _capture(tester, key, '07_all_19_icons_grid.png');
  });

  Future<void> shootAntigravityPlugin(
    WidgetTester tester, {
    required String themeName,
    required String fileName,
  }) async {
    final errors = _captureFlutterErrors();
    await _setTheme(tester, themeName);
    await _primeRasterIconFiles(tester, [
      p.join(iconDir, 'antigravity.png'),
      p.join(_pluginsSourceDir, 'antigravity', 'icon.png'),
    ]);

    final now = DateTime.now();
    final quota = PluginQuotaSnapshot(
      account: 'le***un@gmail.com',
      updatedAt: now
          .subtract(const Duration(minutes: 2))
          .millisecondsSinceEpoch,
      groups: [
        PluginQuotaGroup(
          name: const LocalizedText.plain('Gemini Models'),
          description: const LocalizedText.plain(
            'Gemini 3 Pro, Gemini 3 Flash',
          ),
          buckets: [
            PluginQuotaBucket(
              id: 'gemini-5h',
              window: '5h',
              name: const LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
              remainingFraction: 0.82,
              resetTime: now
                  .add(const Duration(hours: 4, minutes: 38))
                  .toUtc()
                  .toIso8601String(),
            ),
            PluginQuotaBucket(
              id: 'gemini-weekly',
              window: 'weekly',
              name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
              remainingFraction: 0.64,
              resetTime: now
                  .add(const Duration(days: 3, hours: 6))
                  .toUtc()
                  .toIso8601String(),
            ),
          ],
        ),
        PluginQuotaGroup(
          name: const LocalizedText.plain('Claude & GPT Models'),
          buckets: [
            PluginQuotaBucket(
              id: '3p-5h',
              window: '5h',
              name: const LocalizedText({'en': '5 hours', 'zh': '5 小时'}),
              remainingFraction: 0.95,
              resetTime: now
                  .add(const Duration(hours: 4, minutes: 51))
                  .toUtc()
                  .toIso8601String(),
            ),
            PluginQuotaBucket(
              id: '3p-weekly',
              window: 'weekly',
              name: const LocalizedText({'en': 'Weekly', 'zh': '每周'}),
              remainingFraction: 0.28,
              resetTime: now
                  .add(const Duration(days: 1, hours: 14))
                  .toUtc()
                  .toIso8601String(),
            ),
          ],
        ),
      ],
    );
    final panel = PluginStatusPanel(
      setupStage: PluginSetupStage.ready,
      account: 'le***un@gmail.com',
      version: '1.5.31',
      latestVersion: '1.5.32',
      cards: [
        const PluginStatusCard(
          id: 'cli',
          title: LocalizedText.plain('Antigravity CLI'),
          subtitle: LocalizedText({
            'en': "Google's official Antigravity CLI, installed and updated automatically.",
            'zh': 'Google 官方的 Antigravity CLI，自动安装并保持最新。仅通过官方 ACP 协议通信。',
          }),
          badge: PluginStatusBadge(
            label: LocalizedText({'en': 'Update available', 'zh': '有新版本'}),
            tone: PluginBadgeTone.warning,
          ),
          rows: [
            PluginStatusRow(
              label: LocalizedText({'en': 'Version', 'zh': '版本'}),
              value: LocalizedText.plain('1.5.31'),
              monospace: true,
            ),
            PluginStatusRow(
              label: LocalizedText({'en': 'Latest', 'zh': '最新版本'}),
              value: LocalizedText({
                'en': 'Version 1.5.32 is out',
                'zh': '有新版本 1.5.32',
              }),
            ),
          ],
          actions: [
            PluginActionSpec(
              id: 'update',
              label: LocalizedText({'en': 'Update', 'zh': '更新'}),
              icon: 'cloud-download',
              style: PluginActionStyle.primary,
            ),
          ],
        ),
        const PluginStatusCard(
          id: 'account',
          title: LocalizedText({'en': 'Google Account', 'zh': 'Google 账号'}),
          subtitle: LocalizedText({
            'en': 'Signing in opens the browser.',
            'zh': '登录会打开浏览器。登录状态与终端里的 Antigravity CLI 共用。',
          }),
          badge: PluginStatusBadge(
            label: LocalizedText({'en': 'Signed in', 'zh': '已登录'}),
            tone: PluginBadgeTone.success,
          ),
          rows: [
            PluginStatusRow(
              label: LocalizedText({'en': 'Account', 'zh': '账号'}),
              value: LocalizedText.plain('le***un@gmail.com'),
              copyValue: 'le***un@gmail.com',
            ),
            PluginStatusRow(
              label: LocalizedText({'en': 'Models', 'zh': '模型'}),
              value: LocalizedText({'en': '6 available', 'zh': '6 个可用'}),
            ),
          ],
          actions: [
            PluginActionSpec(
              id: 'refreshModels',
              label: LocalizedText({'en': 'Refresh models', 'zh': '刷新模型'}),
              icon: 'refresh',
            ),
            PluginActionSpec(
              id: 'switchAccount',
              label: LocalizedText({'en': 'Switch', 'zh': '切换账号'}),
              icon: 'sync',
            ),
            PluginActionSpec(
              id: 'signOut',
              label: LocalizedText({'en': 'Sign Out', 'zh': '退出登录'}),
              icon: 'sign-out',
              style: PluginActionStyle.danger,
            ),
          ],
        ),
        PluginStatusCard(
          id: 'quota',
          title: const LocalizedText({'en': 'Plan usage', 'zh': '套餐用量'}),
          subtitle: const LocalizedText({
            'en': 'Runs local /usage with zero token cost.',
            'zh': '调用官方 CLI 内置的本地 /usage 指令查询配额，不触发模型推理、不消耗 token。',
          }),
          quotaGroups: quota.groups,
          rows: const [
            PluginStatusRow(
              label: LocalizedText({'en': 'Last updated', 'zh': '上次更新'}),
              value: LocalizedText({'en': '2 minutes ago', 'zh': '2 分钟前'}),
            ),
          ],
          actions: const [
            PluginActionSpec(
              id: 'refreshQuota',
              label: LocalizedText({'en': 'Refresh quota', 'zh': '刷新用量'}),
              icon: 'refresh',
            ),
          ],
        ),
      ],
    );

    const installedIds = ['antigravity', 'codex', 'gemini', 'auggie'];
    final manager = _ShotPluginManager(
      installed: [for (final id in installedIds) _loadRealRecord(id)],
      catalog: catalog,
      catalogIconDir: iconDir,
      installDirs: {
        for (final id in installedIds) id: p.join(_pluginsSourceDir, id),
      },
      configs: const {
        'antigravity': {'binaryPath': '', 'autoWarm': true},
      },
      statuses: {'antigravity': panel},
      quotas: {'antigravity': quota},
      healthCheck: (_) async => const PluginHealthCheck(
        status: KernelHealthStatus.ready,
        version: '1.5.31',
      ),
    );
    addTearDown(manager.dispose);

    final key = await _pumpApp(
      tester,
      size: const Size(1280, 1280),
      home: Scaffold(
        backgroundColor: AppColors.conversationSurface,
        body: PluginsView(
          store: const _ShotCustomizationStore([]),
          manager: manager,
          pluginId: 'antigravity',
          showTitleBar: false,
          island: AppColors.conversationSurface,
          onClose: () {},
          onCreateWithChat: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Antigravity'), findsWidgets);
    expect(find.text('有新版本'), findsOneWidget);
    expect(find.text('le***un@gmail.com'), findsOneWidget);
    expect(find.text('套餐用量'), findsOneWidget);
    expect(find.text('Gemini Models'), findsOneWidget);
    expect(find.text('Claude & GPT Models'), findsOneWidget);
    expect(find.text('后台预热进程'), findsOneWidget);
    expect(find.text('CLI 路径'), findsOneWidget);
    _expectNoForbiddenTerms(tester);
    _expectNoErrors(tester, errors);
    await _capture(tester, key, fileName);
  }

  testWidgets('08 antigravity plugin dark (zh) with status panel & quota', (
    tester,
  ) async {
    await shootAntigravityPlugin(
      tester,
      themeName: 'Bao Dark',
      fileName: '08_antigravity_plugin_dark.png',
    );
  });

  testWidgets('09 antigravity plugin light (zh) with status panel & quota', (
    tester,
  ) async {
    await shootAntigravityPlugin(
      tester,
      themeName: 'Bao Light',
      fileName: '09_antigravity_plugin_light.png',
    );
  });
}
