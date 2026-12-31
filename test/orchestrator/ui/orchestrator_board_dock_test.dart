import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/panels/panel_card.dart' show DockBar;
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart'
    show ChatKernelAvatar;
import 'package:baocode/chat/widgets/edge_fade_mask.dart';
import 'package:baocode/chat/widgets/pixel_loader.dart';
import 'package:baocode/chat/widgets/scroll_edge_fade.dart';
import 'package:baocode/chat/widgets/shimmer_text.dart';
import 'package:baocode/icons/brand_logos.dart' show BrandLogo, ClaudeColorLogo;
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/kernel_plugin_manager.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_board_feed.dart';
import 'package:baocode/orchestrator/ui/orchestrator_graph_view.dart';
import 'package:baocode/orchestrator/ui/orchestrator_running_bar.dart';
import 'package:baocode/orchestrator/ui/orchestrator_side_panel.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';
import 'package:baocode/theme/theme_optical_widgets.dart'
    show OpticalControlSurface, OpticalControlTier, OpticalRunningBorder;
import 'package:baocode/theme/thickness_border.dart'
    show ThicknessBorderDecoration;
import 'package:baocode/theme/workbench_theme.dart'
    show ThemeSettingDefaults, WorkbenchThemeService;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingSessionLinkHost extends ChangeNotifier
    implements SessionLinkHost {
  final List<String> opened = [];

  @override
  String? titleOf(String id) => id;

  @override
  HandedStatus? statusOf(String id) => HandedStatus.running;

  @override
  String? modelOf(String id) => null;

  @override
  Listenable get statuses => this;

  @override
  void open(String id) => opened.add(id);

  @override
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session) =>
      ValueNotifier(const []);
}

class _TestHostDelegate extends NoopOrchestratorHostDelegate {
  _TestHostDelegate({
    Map<String, OrchestratorLiveProbe>? probes,
    this.coordinatorDefaultsValue,
  }) : _mutableProbes = Map<String, OrchestratorLiveProbe>.of(
         probes ?? const {},
       );

  final Map<String, OrchestratorLiveProbe> _mutableProbes;
  ({String agentId, String modelId, String effort})? coordinatorDefaultsValue;
  bool coordinatorWorking = false;
  OrchestratorRuntime? _runtime;
  int stopAllCalls = 0;
  final List<String> pausedMembers = [];
  final List<String> resumedMembers = [];
  int pauseCoordinatorCalls = 0;
  int resumeCoordinatorCalls = 0;

  Completer<void>? pauseGate;
  Completer<void>? resumeGate;
  Object? pauseError;
  Object? resumeError;

  @override
  bool isCoordinatorWorking() => coordinatorWorking;

  @override
  ({String agentId, String modelId, String effort})? coordinatorDefaults() =>
      coordinatorDefaultsValue;

  @override
  void attachRuntime(OrchestratorRuntime runtime) {
    _runtime = runtime;
  }

  @override
  void detachRuntime() {
    _runtime = null;
  }

  void setProbe(String name, OrchestratorLiveProbe probe) {
    _mutableProbes[name] = probe;
  }

  @override
  OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      _mutableProbes[name] ??
      (sessionId != null ? _mutableProbes[sessionId] : null) ??
      OrchestratorLiveProbe.empty;

  @override
  Future<void> pauseMember(OrchestratorMemberView member) async {
    pausedMembers.add(member.name);
    if (pauseGate case final gate?) {
      await gate.future;
    }
    if (pauseError case final err?) {
      throw err;
    }
    final p = _mutableProbes[member.name] ?? OrchestratorLiveProbe.empty;
    _mutableProbes[member.name] = OrchestratorLiveProbe(
      isOpen: p.isOpen,
      isStreaming: false,
      stepsCount: p.stepsCount,
      currentActivity: p.currentActivity,
      failure: p.failure,
      failureIsQuota: p.failureIsQuota,
    );
    _runtime?.notifyLiveChanged();
  }

  @override
  Future<void> pauseCoordinator() async {
    pauseCoordinatorCalls += 1;
    if (pauseGate case final gate?) {
      await gate.future;
    }
    if (pauseError case final err?) {
      throw err;
    }
  }

  @override
  Future<void> resumeMember({
    required OrchestratorMemberView member,
    String? text,
  }) async {
    resumedMembers.add(member.name);
    if (resumeGate case final gate?) {
      await gate.future;
    }
    if (resumeError case final err?) {
      throw err;
    }
    final p = _mutableProbes[member.name] ?? OrchestratorLiveProbe.empty;
    _mutableProbes[member.name] = OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: true,
      stepsCount: p.stepsCount,
      currentActivity: '继续执行',
      failure: p.failure,
      failureIsQuota: p.failureIsQuota,
    );
    _runtime?.notifyLiveChanged();
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    resumeCoordinatorCalls += 1;
    if (resumeGate case final gate?) {
      await gate.future;
    }
    if (resumeError case final err?) {
      throw err;
    }
  }

  @override
  void stopAllMembers() {
    stopAllCalls += 1;
    for (final key in _mutableProbes.keys.toList()) {
      final p = _mutableProbes[key]!;
      if (p.isStreaming) {
        _mutableProbes[key] = OrchestratorLiveProbe(
          isOpen: p.isOpen,
          isStreaming: false,
          stepsCount: p.stepsCount,
          currentActivity: '',
          failure: p.failure,
          failureIsQuota: p.failureIsQuota,
        );
      }
    }
    _runtime?.notifyLiveChanged();
  }
}

class _StubPluginManager extends KernelPluginManager {
  _StubPluginManager({
    this.installedPlugins = const [],
    this.customEndpoints = const {},
  });

  final List<InstalledPluginRecord> installedPlugins;
  final Map<
    String,
    ({String label, Widget Function(double size, Color color)? iconBuilder})
  >
  customEndpoints;

  @override
  List<InstalledPluginRecord> get installed => installedPlugins;

  @override
  ({String label, Widget Function(double size, Color color)? iconBuilder})?
  endpointOf(String id) => customEndpoints[id] ?? super.endpointOf(id);

  @override
  List<CatalogEntry> get catalog => const [];

  @override
  Map<String, PluginCliProbe> get cliProbes => const {};

  @override
  bool get initialized => true;

  @override
  BunRuntime get bun => BunRuntime.instance;

  @override
  String? installDirOf(String id) => null;

  @override
  Future<void> initialize() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _MinimalKernel implements AgentKernel {
  final StreamController<KernelEvent> _events = StreamController.broadcast();

  @override
  late final KernelDescriptor descriptor = KernelDescriptor(
    id: 'test',
    label: 'Test',
    icon: Icons.terminal,
    description: 'Test kernel',
    create: (_) => this,
  );

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'sess-struct-1';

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
  void release({bool force = false}) {}

  @override
  Future<void> get stopped => Future.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

Widget _wrapPanel({
  required Widget child,
  SessionLinkHost? linkHost,
  double width = 620,
  double height = 540,
  Locale? locale,
}) {
  Widget body = SizedBox(width: width, height: height, child: child);
  if (linkHost != null) {
    body = SessionLinks(host: linkHost, child: body);
  }
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: body),
  );
}

Widget _wrapBar({
  required Widget child,
  double width = 620,
  double height = 120,
  Locale locale = const Locale('zh'),
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: width,
            height: height,
            child: Align(alignment: Alignment.bottomCenter, child: child),
          ),
        ),
      ),
    ),
  );
}

OrchestratorRuntime _makeRuntime({
  required _TestHostDelegate host,
  String sessionId = 'coord-sess-1',
  bool enter = true,
}) {
  final rt = OrchestratorRuntime(
    runtimeId: 'test-$sessionId',
    sessionId: sessionId,
    host: host,
    boardStore: OrchestratorBoardStore(
      storage: MemoryOrchestratorBoardStorage(),
    ),
    clock: () => DateTime.utc(2026, 12, 25, 9, 15, 30),
  );
  if (enter) rt.enter();
  return rt;
}

/// Pumps enough discrete frames to finish expand/collapse + outer AnimatedSize
/// transitions even when working [PixelLoader] or [OpticalRunningBorder]
/// widgets run repeating frames.
Future<void> _settleDock(WidgetTester tester) async {
  for (var i = 0; i < 7; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  group('OrchestratorRunningBar visibility, kernel icons, overflow & themes', () {
    test('resolveOrchestratorAgentKernelId strictly resolves agent/kernel id and never returns model brands', () {
      expect(
        resolveOrchestratorAgentKernelId(
          agent: 'claude-code',
          model: '@provider/deepseek-v4.1-flash',
        ),
        'claude-code',
      );
      expect(
        resolveOrchestratorAgentKernelId(
          agent: 'claude-code',
          model: '@plugin:antigravity/claude-opus-4-6',
        ),
        'antigravity',
      );
      expect(
        resolveOrchestratorAgentKernelId(
          agent: 'antigravity',
          model: 'claude-opus-4-6',
        ),
        'antigravity',
      );
      expect(
        resolveOrchestratorAgentKernelId(
          agent: 'codex',
          model: 'gpt-5.4-codex',
        ),
        'codex',
      );
      expect(
        resolveOrchestratorAgentKernelId(
          agent: 'workbuddy',
          model: 'gemini-3-pro',
        ),
        'workbuddy',
      );
      expect(
        resolveOrchestratorAgentKernelId(agent: '', model: 'qwen-max'),
        'claude-code',
      );
    });

    testWidgets(
      'hidden when null, empty, or all workers idle; appears only while running or alerted and triggers onTap',
      (tester) async {
        await tester.pumpWidget(
          _wrapBar(child: const OrchestratorRunningBar(runtime: null)),
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey('orchestrator-running-bar-none')),
              )
              .height,
          0.0,
        );

        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'bar-vis-1');
        addTearDown(runtime.dispose);

        var tapCount = 0;
        await tester.pumpWidget(
          _wrapBar(
            child: OrchestratorRunningBar(
              runtime: runtime,
              onTap: () => tapCount += 1,
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );

        // Spawn an idle (waiting) worker -> bar stays hidden at 0px!
        host.setProbe(
          'idle-w',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        await runtime.setTitle('重构编排器');
        await runtime.recordSpawn(
          name: 'idle-w',
          sessionId: 'sid-idle',
          agent: 'claude-code',
          model: '@provider/deepseek-v4.1-flash',
          brief: '等待指令',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar')),
          findsNothing,
        );

        // Worker starts running -> bar appears with ClaudeColorLogo (NEVER DeepSeek!).
        host.setProbe(
          'idle-w',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            currentActivity: '编码中',
          ),
        );
        runtime.notifyLiveChanged();
        await _settleDock(tester);

        expect(
          find.byKey(const ValueKey('orchestrator-running-bar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-idle-w')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-running-icon-stack')),
            matching: find.byType(ClaudeColorLogo),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-running-ticker')),
            matching: find.byType(ClaudeColorLogo),
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate((w) => w is BrandLogo && w.name == 'deepseek'),
          findsNothing,
        );
        expect(find.text('正在运行 1'), findsOneWidget);
        expect(find.text('idle-w · 编码中', findRichText: true), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );

        // Tapping the bar invokes onTap callback (to open right side panel).
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-running-bar')),
        );
        expect(tapCount, 1);

        // Worker finishes -> bar auto-collapses back to 0px.
        host.setProbe(
          'idle-w',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        runtime.notifyLiveChanged();
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar')),
          findsNothing,
        );

        // Immediate coordinator quota/auth or stall alert shows the bar even at 0 running.
        runtime.setCoordinatorBlock(
          OrchestratorCoordinatorBlock(
            kind: OrchestratorCoordinatorBlockKind.quota,
            reason: 'Quota reached',
            detectedAt: DateTime.utc(2026, 12, 28, 10, 0),
          ),
        );
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar')),
          findsOneWidget,
        );
        expect(find.text('额度受限'), findsOneWidget);

        runtime.setCoordinatorBlock(
          OrchestratorCoordinatorBlock(
            kind: OrchestratorCoordinatorBlockKind.auth,
            reason: '401 Unauthorized',
            detectedAt: DateTime.utc(2026, 12, 28, 10, 0),
          ),
        );
        await _settleDock(tester);
        expect(find.text('需登录'), findsOneWidget);

        runtime.clearCoordinatorBlock();
        runtime.recordStallAlert(
          OrchestratorStallAlert(
            seq: 2,
            reason: '所有成员静默',
            createdAt: DateTime.utc(2026, 12, 28, 10, 1),
          ),
        );
        await _settleDock(tester);
        expect(find.text('协作停滞'), findsOneWidget);

        runtime.clearStallAlert();
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-running-bar-none')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'stacks at most 5 circular kernel icons with +N overflow across zh/en/vi, narrow widths, and optical themes',
      (tester) async {
        final previous = WorkbenchThemeService.instance;
        final themes = WorkbenchThemeService();
        WorkbenchThemeService.instance = themes;
        addTearDown(() {
          WorkbenchThemeService.instance = previous;
          themes.dispose();
        });

        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'bar-stack-1');
        addTearDown(runtime.dispose);
        await runtime.setTitle('超长标题验证窄宽自动省略不溢出');

        final agents = [
          ('claude-code', '@provider/deepseek-v4.1-flash'),
          ('codex', 'gpt-5.4-codex'),
          ('antigravity', 'claude-opus-4-6'),
          ('workbuddy', 'custom-model'),
          ('claude-code', 'claude-sonnet-4-6'),
          ('codex', 'gpt-5.4-mini'),
          ('antigravity', 'gemini-4-neon'),
          ('claude-code', 'claude-opus-4-6'),
          ('codex', 'gpt-5.4-codex'),
          ('workbuddy', 'custom-model'),
          ('claude-code', 'claude-sonnet-4-6'),
          ('codex', 'gpt-5.4-mini'),
        ];
        for (var i = 0; i < agents.length; i++) {
          final name = 'w-${i + 1}';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: 'running',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: agents[i].$1,
            model: agents[i].$2,
            brief: 'slice ${i + 1}',
          );
        }

        // 12 running workers at wide width -> 5 circular icons + "+7" overflow + "正在运行 12".
        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);

        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-w-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-w-5')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-w-6')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsOneWidget,
        );
        expect(find.text('+7'), findsOneWidget);
        expect(find.text('正在运行 12'), findsOneWidget);

        // Verify EN and VI locales.
        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('en'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(find.text('+7'), findsOneWidget);
        expect(find.text('Running 12'), findsOneWidget);

        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('vi'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(find.text('+7'), findsOneWidget);
        expect(find.text('Đang chạy 12'), findsOneWidget);

        // Verify zero layout overflow on narrow widths + 2.0x textScale across
        // both Bao Light and Obsidian Indigo optical themes.
        for (final themeName in const [
          ThemeSettingDefaults.colorThemeLight,
          ThemeSettingDefaults.colorThemeObsidianIndigo,
        ]) {
          themes.restore(setting: themeName);
          for (final width in const [160.0, 220.0, 320.0]) {
            await tester.pumpWidget(
              _wrapBar(
                width: width,
                textScale: width == 160.0 ? 2.0 : 1.0,
                locale: const Locale('zh'),
                child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
              ),
            );
            await _settleDock(tester);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      '104 running workers renders 5 circular badges + +99 overflow + 正在运行 104 and skips rebuilds on pure step-count ticks',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'bar-104');
        addTearDown(runtime.dispose);

        for (var i = 1; i <= 104; i++) {
          final name = 'w-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 1,
              currentActivity: 'working',
            ),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i % 3 == 0
                ? 'codex'
                : (i % 3 == 1 ? 'claude-code' : 'antigravity'),
            model: i % 3 == 1 ? '@provider/deepseek-v4.1-flash' : 'default',
            brief: 'task $i',
          );
        }

        OrchestratorRunningBar.debugBuildCount = 0;
        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);

        final badges = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(
                    'orchestrator-running-badge-',
                  ),
            )
            .evaluate()
            .length;
        expect(badges, 5);
        expect(find.text('+99'), findsOneWidget);
        expect(find.text('正在运行 104'), findsOneWidget);

        // Pure step-count ticks with unchanged currentActivity MUST trigger
        // ZERO rebuilds of OrchestratorRunningBar.
        final buildsBefore = OrchestratorRunningBar.debugBuildCount;
        expect(buildsBefore, greaterThan(0));
        for (var tick = 2; tick <= 10; tick++) {
          host.setProbe(
            'w-1',
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: tick,
              currentActivity: 'working',
            ),
          );
          runtime.notifyLiveChanged(structural: false);
        }
        await tester.pump();
        expect(OrchestratorRunningBar.debugBuildCount, buildsBefore);
        expect(find.text('+99'), findsOneWidget);
        expect(find.text('正在运行 104'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'non-interactive bar (onTap == null) omits chevron, tooltip, button semantics, and hover highlight',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'solo': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: 'running',
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'bar-non-tap');
        addTearDown(runtime.dispose);
        await runtime.recordSpawn(
          name: 'solo',
          sessionId: 'sid-solo',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'work',
        );

        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: null),
          ),
        );
        await _settleDock(tester);

        final bar = find.byKey(const ValueKey('orchestrator-running-bar'));
        expect(bar, findsOneWidget);
        expect(find.byIcon(Codicons.chevronRight), findsNothing);
        expect(
          find.byWidgetPredicate((w) => w is Tooltip && w.message == '打开编排面板'),
          findsNothing,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.button == true,
          ),
          findsNothing,
        );

        // Hovering does not trigger hover highlight or crash.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();
        await mouse.moveTo(tester.getCenter(bar));
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'resolves plugin icons via KernelPluginManager and falls back cleanly for plugins without icons',
      (tester) async {
        final prevManager = KernelPluginManager.current;
        final stubManager = _StubPluginManager(
          installedPlugins: [
            InstalledPluginRecord(
              id: 'workbuddy',
              name: '@baocode/kernel-workbuddy',
              version: '1.0.0',
              source: 'local:workbuddy',
              enabled: true,
              installedAt: DateTime(2026),
              manifest: const KernelPluginManifest(
                id: 'workbuddy',
                name: '@baocode/kernel-workbuddy',
                version: '1.0.0',
                label: 'WorkBuddy',
                description: 'WorkBuddy kernel',
                entry: 'index.ts',
                icon: BrandPluginIcon('vercel'),
              ),
            ),
            InstalledPluginRecord(
              id: 'no-icon-acp',
              name: '@baocode/kernel-no-icon',
              version: '1.0.0',
              source: 'local:no-icon',
              enabled: true,
              installedAt: DateTime(2026),
              manifest: const KernelPluginManifest(
                id: 'no-icon-acp',
                name: '@baocode/kernel-no-icon',
                version: '1.0.0',
                label: 'NoIcon',
                description: 'Plugin without custom icon',
                entry: 'index.ts',
              ),
            ),
          ],
          customEndpoints: {
            'custom-ep': (
              label: 'CustomEP',
              iconBuilder: (size, _) => Icon(
                Icons.bolt_rounded,
                key: const ValueKey('custom-endpoint-icon'),
                size: size,
              ),
            ),
          },
        );
        KernelPluginManager.current = stubManager;
        addTearDown(() {
          KernelPluginManager.current = prevManager;
          stubManager.dispose();
        });

        final host = _TestHostDelegate(
          probes: {
            'wb': const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
            'ep': const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
            'plain': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'bar-plugins');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'wb',
          sessionId: 'sid-wb',
          agent: 'workbuddy',
          model: 'deepseek-r1',
          brief: 'workbuddy slice',
        );
        await runtime.recordSpawn(
          name: 'ep',
          sessionId: 'sid-ep',
          agent: 'custom-ep',
          model: 'gemini-3-pro',
          brief: 'endpoint slice',
        );
        await runtime.recordSpawn(
          name: 'plain',
          sessionId: 'sid-plain',
          agent: 'no-icon-acp',
          model: 'qwen-max',
          brief: 'no icon slice',
        );

        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);

        // Installed manifest icon (BrandPluginIcon('vercel')) rendered in both
        // the right badge stack and left ticker, NOT DeepSeek!
        final stackFinder = find.byKey(
          const ValueKey('orchestrator-running-icon-stack'),
        );
        expect(
          find.descendant(
            of: stackFinder,
            matching: find.byWidgetPredicate(
              (w) => w is BrandLogo && w.name == 'vercel',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-running-ticker')),
            matching: find.byWidgetPredicate(
              (w) => w is BrandLogo && w.name == 'vercel',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate((w) => w is BrandLogo && w.name == 'deepseek'),
          findsNothing,
        );
        // Custom endpoint iconBuilder rendered.
        expect(
          find.byKey(const ValueKey('custom-endpoint-icon')),
          findsOneWidget,
        );
        // Missing plugin icon falls back cleanly to generic hub icon (NOT Qwen!).
        expect(find.byIcon(Icons.hub_outlined), findsOneWidget);
        expect(
          find.byWidgetPredicate((w) => w is BrandLogo && w.name == 'qwen'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'renders running icons together with warning indicator cleanly at normal and narrow widths',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'ok': const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
            'err': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
              failure: 'tool crashed',
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'bar-warn');
        addTearDown(runtime.dispose);
        await runtime.setTitle('运行中带告警看板');
        await runtime.recordSpawn(
          name: 'ok',
          sessionId: 'sid-ok',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'ok',
        );
        await runtime.recordSpawn(
          name: 'err',
          sessionId: 'sid-err',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'err',
        );

        for (final width in const [560.0, 280.0, 220.0, 160.0]) {
          await tester.pumpWidget(
            _wrapBar(
              width: width,
              locale: const Locale('zh'),
              child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
            ),
          );
          await _settleDock(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('正在运行 1'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('orchestrator-running-warning')),
            findsOneWidget,
          );
          if (width >= 280.0) {
            expect(find.text('1 异常'), findsOneWidget);
          }
        }
      },
    );
  });

  group('OrchestratorSidePanel tab order, persistence & Agents tab', () {
    testWidgets(
      'orders tabs 总览 / 智能体 / 工作过程 left-to-right, defaults to graph canvas, updates Agents on live ticks, and shows empty activity state',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'alpha': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 3,
              currentActivity: '初始构建',
            ),
            'beta': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'tab-order-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-alpha',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          brief: '任务 alpha',
        );
        await runtime.recordSpawn(
          name: 'beta',
          sessionId: 'sid-beta',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '任务 beta',
        );
        await runtime.postMessage(from: 'alpha', text: '@beta 接口已就绪');

        final opened = <OrchestratorMemberView>[];
        await tester.pumpWidget(
          _wrapPanel(
            width: 560,
            height: 620,
            child: OrchestratorSidePanel(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await _settleDock(tester);

        // Verify left-to-right order & labels: 总览, 智能体, 工作过程.
        final overviewTab = find.byKey(
          const ValueKey('orchestrator-tab-overview'),
        );
        final agentsTab = find.byKey(const ValueKey('orchestrator-tab-agents'));
        final activityTab = find.byKey(
          const ValueKey('orchestrator-tab-activity'),
        );
        expect(overviewTab, findsOneWidget);
        expect(agentsTab, findsOneWidget);
        expect(activityTab, findsOneWidget);

        expect(
          find.descendant(of: overviewTab, matching: find.text('总览')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: agentsTab, matching: find.text('智能体')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: activityTab, matching: find.text('工作过程')),
          findsOneWidget,
        );

        final overviewX = tester.getTopLeft(overviewTab).dx;
        final agentsX = tester.getTopLeft(agentsTab).dx;
        final activityX = tester.getTopLeft(activityTab).dx;
        expect(overviewX, lessThan(agentsX));
        expect(agentsX, lessThan(activityX));

        // Tab counts: edgeCount, activeCount, msgCount.
        final snap = runtime.snapshot;
        expect(
          find.descendant(
            of: overviewTab,
            matching: find.text('${snap.edges.length}'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: agentsTab,
            matching: find.text('${snap.activeMemberCount}'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: activityTab,
            matching: find.text('${snap.messages.length}'),
          ),
          findsOneWidget,
        );

        // Default tab is 总览 rendering full-height OrchestratorGraphView.
        expect(
          find.byKey(const ValueKey('orchestrator-graph-tab-view')),
          findsOneWidget,
        );
        expect(find.byType(OrchestratorGraphView), findsOneWidget);
        expect(
          tester.getSize(find.byType(InteractiveViewer)).height,
          greaterThan(500),
        );

        // Switch to 智能体 -> live non-structural ticks still refresh member row.
        await tester.tap(agentsTab);
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-overview-scroll')),
          findsOneWidget,
        );
        expect(find.text('初始构建'), findsOneWidget);
        expect(find.text('3 步 · 1 帖'), findsOneWidget);

        host.setProbe(
          'alpha',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 9,
            currentActivity: '实时更新活动文本',
          ),
        );
        runtime.notifyLiveChanged(structural: false);
        await _settleDock(tester);
        expect(find.text('实时更新活动文本'), findsOneWidget);
        expect(find.text('9 步 · 1 帖'), findsOneWidget);

        // Switch to 工作过程 -> tapping sender opens that member's conversation.
        await tester.tap(activityTab);
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-board-feed-view')),
          findsOneWidget,
        );
        expect(find.byType(OrchestratorBoardFeed), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('board-msg-3')),
            matching: find.text('alpha'),
          ),
        );
        expect(opened.map((m) => m.name), ['alpha']);

        // Empty board activity tab shows updated empty-state copy & hides 0 edge count.
        final emptyRuntime = _makeRuntime(
          host: _TestHostDelegate(),
          sessionId: 'tab-order-empty',
        );
        addTearDown(emptyRuntime.dispose);
        await tester.pumpWidget(
          _wrapPanel(
            width: 560,
            height: 480,
            child: OrchestratorSidePanel(runtime: emptyRuntime),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-tab-overview')),
            matching: find.text('0'),
          ),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-tab-activity')),
        );
        await tester.pumpAndSettle();
        expect(find.text('暂无工作过程记录'), findsOneWidget);
        expect(find.text('消息板暂无记录'), findsNothing);
      },
    );

    testWidgets('persists active sub-tab per stateKey', (tester) async {
      final keyA = Object();
      final keyB = Object();
      final host = _TestHostDelegate(
        probes: {
          'alpha': const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: false,
          ),
        },
      );
      final runtimeA = _makeRuntime(host: host, sessionId: 'persist-a');
      final runtimeB = _makeRuntime(host: host, sessionId: 'persist-b');
      addTearDown(() {
        runtimeA.dispose();
        runtimeB.dispose();
      });

      await runtimeA.recordSpawn(
        name: 'alpha',
        sessionId: 'sid-a',
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'task A',
      );
      await runtimeB.recordSpawn(
        name: 'alpha',
        sessionId: 'sid-b',
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'task B',
      );

      await tester.pumpWidget(
        _wrapPanel(
          child: OrchestratorSidePanel(runtime: runtimeA, stateKey: keyA),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-graph-tab-view')),
        findsOneWidget,
      );

      // Switch session A to Activity (工作过程) tab.
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-activity')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-board-feed-view')),
        findsOneWidget,
      );

      // Switch to session B -> starts on default Overview (关系图) tab, then switch to Agents (智能体).
      await tester.pumpWidget(
        _wrapPanel(
          child: OrchestratorSidePanel(runtime: runtimeB, stateKey: keyB),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-graph-tab-view')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-overview-scroll')),
        findsOneWidget,
      );

      // Switch back to session A -> remembered Activity tab.
      await tester.pumpWidget(
        _wrapPanel(
          child: OrchestratorSidePanel(runtime: runtimeA, stateKey: keyA),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-board-feed-view')),
        findsOneWidget,
      );

      // Switch back to session B -> remembered Agents tab.
      await tester.pumpWidget(
        _wrapPanel(
          child: OrchestratorSidePanel(runtime: runtimeB, stateKey: keyB),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-overview-scroll')),
        findsOneWidget,
      );
    });
    testWidgets(
      'orders working first, hides killed until toggled, opens member via callback & SessionLinks, shows alerts & stop button',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'waiter': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
              stepsCount: 2,
              currentActivity: '',
            ),
            'worker': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 7,
              currentActivity: '运行 widget 测试',
            ),
            'broken': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
              failure: '429 rate limited',
              failureIsQuota: true,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'overview-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'waiter',
          sessionId: 'sid-waiter',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '等待接口',
        );
        await runtime.recordSpawn(
          name: 'worker',
          sessionId: 'sid-worker',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          effort: 'high',
          brief: '编写测试',
        );
        await runtime.recordSpawn(
          name: 'broken',
          sessionId: 'sid-broken',
          agent: 'antigravity',
          model: '@plugin:antigravity/gemini-4-neon',
          brief: '检查日志',
        );
        await runtime.recordSpawn(
          name: 'old-helper',
          sessionId: 'sid-old',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '临时排查',
        );
        await runtime.recordKill('old-helper', reason: 'done');
        await runtime.postMessage(
          from: 'waiter',
          text: '@worker [done] 接口已就绪，等待下游确认',
        );
        runtime.recordStallAlert(
          OrchestratorStallAlert(
            seq: 5,
            reason: '所有成员已静默 4 秒',
            targetName: 'waiter',
            createdAt: DateTime.utc(2026, 12, 25, 9, 16, 0),
          ),
        );

        final openedCallbacks = <OrchestratorMemberView>[];
        final sessionKey = Object();

        await tester.pumpWidget(
          _wrapPanel(
            child: OrchestratorSidePanel(
              runtime: runtime,
              stateKey: sessionKey,
              onOpenMember: openedCallbacks.add,
            ),
          ),
        );
        await _settleDock(tester);

        // Switch to 智能体 tab to inspect member list & alert strip.
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
        await _settleDock(tester);

        // Header shows default title, warning, and factual working/waiting counts.
        expect(find.text('编排协作'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-panel-warning')),
          findsOneWidget,
        );
        expect(find.text('1 工作中 · 2 等待'), findsOneWidget);

        // Alert strip renders stall + quota alerts.
        expect(
          find.byKey(const ValueKey('orchestrator-dock-alert')),
          findsOneWidget,
        );
        expect(find.textContaining('所有成员已静默 4 秒'), findsOneWidget);
        expect(find.text('broken 额度受限：429 rate limited'), findsOneWidget);
        expect(find.text('429 rate limited'), findsOneWidget);

        // Working member ordered above waiting member.
        final workerY = tester
            .getTopLeft(
              find.byKey(const ValueKey('orchestrator-member-worker')),
            )
            .dy;
        final waiterY = tester
            .getTopLeft(
              find.byKey(const ValueKey('orchestrator-member-waiter')),
            )
            .dy;
        expect(workerY, lessThan(waiterY));

        // Native subagent row UI: PixelLoader.subagent() for working member,
        // ChatKernelAvatar with resolved kernel ids, formatted model/effort,
        // cleaned board-post preview, and counters.
        final workerRow = find.byKey(
          const ValueKey('orchestrator-member-worker'),
        );
        final waiterRow = find.byKey(
          const ValueKey('orchestrator-member-waiter'),
        );
        expect(
          find.descendant(of: workerRow, matching: find.byType(PixelLoader)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: waiterRow, matching: find.byType(PixelLoader)),
          findsNothing,
        );
        final workerAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: workerRow,
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(workerAvatar.kernelId, 'codex');
        final brokenAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-member-broken')),
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(brokenAvatar.kernelId, 'antigravity');
        expect(find.text('gpt-5.4-codex · High'), findsOneWidget);
        expect(find.text('运行 widget 测试'), findsOneWidget);
        expect(find.text('7 步'), findsOneWidget);
        expect(find.text('接口已就绪，等待下游确认'), findsOneWidget);

        // Killed member hidden behind toggle until tapped; uses muted opacity
        // without ugly strikethrough decoration.
        expect(
          find.byKey(const ValueKey('orchestrator-member-old-helper')),
          findsNothing,
        );
        expect(find.text('显示已终止 (1)'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-toggle-killed')),
        );
        await _settleDock(tester);
        final killedRow = find.byKey(
          const ValueKey('orchestrator-member-old-helper'),
        );
        expect(killedRow, findsOneWidget);
        expect(find.text('隐藏已终止 (1)'), findsOneWidget);
        final killedTextWidgets = tester.widgetList<Text>(
          find.descendant(of: killedRow, matching: find.byType(Text)),
        );
        for (final text in killedTextWidgets) {
          expect(text.style?.decoration, isNot(TextDecoration.lineThrough));
        }
        final killedOpacity = tester.widget<Opacity>(
          find.ancestor(of: killedRow, matching: find.byType(Opacity)).first,
        );
        expect(killedOpacity.opacity, lessThan(0.7));

        // Clicking member triggers onOpenMember.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-worker')),
        );
        expect(openedCallbacks.map((m) => m.name), ['worker']);

        // Pause/resume bulk controls are omitted from the side panel.
        expect(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsNothing,
        );

        // Fallback to SessionLinks when onOpenMember is omitted.
        final linkHost = _RecordingSessionLinkHost();
        addTearDown(linkHost.dispose);
        await tester.pumpWidget(
          _wrapPanel(
            linkHost: linkHost,
            child: OrchestratorSidePanel(
              runtime: runtime,
              stateKey: sessionKey,
            ),
          ),
        );
        await _settleDock(tester);
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-worker')),
        );
        expect(linkHost.opened, ['sid-worker']);
      },
    );
  });

  group('OrchestratorSidePanel Activity tab', () {
    testWidgets(
      'filters by poster, highlights @mentions, and clicking #seq citation scrolls & highlights target post',
      (tester) async {
        final host = _TestHostDelegate(
          coordinatorDefaultsValue: (
            agentId: 'antigravity',
            modelId: '@plugin:antigravity/gemini-4-neon',
            effort: 'xhigh',
          ),
          probes: {
            'core-bus': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'dock-ui': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'board-tab-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'core-bus',
          sessionId: 'sid-core',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          effort: 'high',
          brief: '初始化核心总线',
        );
        await runtime.recordSpawn(
          name: 'dock-ui',
          sessionId: 'sid-ui',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '初始化 UI 面板',
        );
        // Add enough posts to make the board scroll.
        for (var i = 1; i <= 8; i++) {
          await runtime.postMessage(
            from: i.isOdd ? 'core-bus' : 'dock-ui',
            text: i == 8
                ? '@core-bus [done] 已按 #1 的规范完成全部面板并验证'
                : '@dock-ui 中间进度更新第 $i 轮，保持同步',
          );
        }

        await tester.pumpWidget(
          _wrapPanel(
            width: 380,
            child: OrchestratorSidePanel(runtime: runtime),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to 工作过程 tab.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-tab-activity')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Selected tab uses BaoCode's raised glass capsule (OpticalControlSurface
        // + ThicknessBorderDecoration), matching Priority popover & reply pills.
        final activityTabSurface = tester.widget<OpticalControlSurface>(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-tab-activity')),
            matching: find.byType(OpticalControlSurface),
          ),
        );
        expect(activityTabSurface.tier, OpticalControlTier.glass);
        expect(
          activityTabSurface.fallbackDecoration,
          isA<ThicknessBorderDecoration>(),
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-tab-overview')),
            matching: find.byType(OpticalControlSurface),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('orchestrator-tab-agents')),
            matching: find.byType(OpticalControlSurface),
          ),
          findsNothing,
        );

        // Poster filter strip is removed.
        expect(find.byKey(const ValueKey('board-filter-all')), findsNothing);
        expect(
          find.byKey(const ValueKey('board-filter-core-bus')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('board-filter-dock-ui')),
          findsNothing,
        );

        // Visible message rows show real ChatKernelAvatar + sender model info.
        final msg10Row = find.byKey(const ValueKey('board-msg-10'));
        expect(msg10Row, findsOneWidget);
        final msg10Avatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: msg10Row,
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(msg10Avatar.kernelId, 'claude-opus-4-6');
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('board-msg-model-10')))
              .data,
          'claude-opus-4-6',
        );

        final msg9Row = find.byKey(const ValueKey('board-msg-9'));
        if (msg9Row.evaluate().isNotEmpty) {
          expect(
            tester
                .widget<Text>(find.byKey(const ValueKey('board-msg-model-9')))
                .data,
            'gpt-5.4-codex · High',
          );
        }

        // Click #1 citation inside post #10 -> reveals & highlights #1!
        final citeFinder = find.byKey(const ValueKey('board-cite-10-1'));
        expect(citeFinder, findsOneWidget);
        await tester.ensureVisible(citeFinder);
        await tester.pumpAndSettle();
        await tester.tap(citeFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        final msg1Row = find.byKey(const ValueKey('board-msg-1'));
        expect(msg1Row, findsOneWidget);
        expect(
          find.byKey(const ValueKey('board-msg-highlight-1')),
          findsOneWidget,
        );
        // Coordinator post #1 also renders ChatKernelAvatar + coordinator model info.
        final coordAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(of: msg1Row, matching: find.byType(ChatKernelAvatar)),
        );
        expect(coordAvatar.kernelId, 'antigravity');
        expect(coordAvatar.outbound, isTrue);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('board-msg-model-1')))
              .data,
          'gemini-4-neon · XHigh',
        );

        // Let highlight timer clear cleanly (static highlight, zero animation).
        await tester.pump(const Duration(milliseconds: 1250));
        expect(
          find.byKey(const ValueKey('board-msg-highlight-1')),
          findsNothing,
        );
      },
    );
  });

  group('OrchestratorSidePanel Overview (Graph) tab & EdgeFadeMask', () {
    testWidgets(
      'uses EdgeFadeMask without header divider or painted shadow, renders graph nodes/edges, opens member on tap, and omits replay scrubber chrome',
      (tester) async {
        final host = _TestHostDelegate(
          coordinatorDefaultsValue: (
            agentId: 'antigravity',
            modelId: '@plugin:antigravity/gemini-4-neon',
            effort: 'xhigh',
          ),
          probes: {
            'core-bus': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'dock-ui': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'verifier': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'graph-tab-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'core-bus',
          sessionId: 'sid-core',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '核心事件总线',
        );
        await runtime.recordSpawn(
          name: 'dock-ui',
          sessionId: 'sid-ui',
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
          effort: 'high',
          brief: '面板 UI',
        );
        await runtime.recordSpawn(
          name: 'verifier',
          sessionId: 'sid-ver',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '只读校验',
        );
        await runtime.postMessage(
          from: '指挥官',
          text: '@all 统一使用事件溯源接口并跑 targeted tests',
        );
        await runtime.postMessage(from: 'core-bus', text: '@dock-ui 接口已冻结，请对接');
        await runtime.postMessage(
          from: 'dock-ui',
          text: '@verifier [done] 面板完成，请验证',
        );

        final opened = <OrchestratorMemberView>[];
        // Test at a narrow 360px viewport to catch any flex/layout overflow!
        await tester.pumpWidget(
          _wrapPanel(
            width: 360,
            child: OrchestratorSidePanel(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Default tab is 总览 (graph view).
        expect(tester.takeException(), isNull);
        // v2 canvas chrome: InteractiveViewer + dot-grid + edge painter + zoom indicator.
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-graph-painter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('canvas-zoom-controls')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('canvas-zoom-percent')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-coordinator')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-core-bus')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-dock-ui')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('graph-node-verifier')),
          findsOneWidget,
        );

        // v2 optical node cards use OpticalControlSurface + OpticalRunningBorder +
        // real ChatKernelAvatar + model subtitles (for coordinator & workers).
        final coordNode = find.byKey(const ValueKey('graph-node-coordinator'));
        final dockNode = find.byKey(const ValueKey('graph-node-dock-ui'));
        expect(
          find.descendant(
            of: coordNode,
            matching: find.byType(OpticalControlSurface),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dockNode,
            matching: find.byType(OpticalRunningBorder),
          ),
          findsOneWidget,
        );
        final coordNodeAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: coordNode,
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(coordNodeAvatar.kernelId, 'antigravity');
        expect(coordNodeAvatar.outbound, isTrue);
        expect(
          find.descendant(
            of: coordNode,
            matching: find.text('gemini-4-neon · XHigh'),
          ),
          findsOneWidget,
        );
        final dockNodeAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: dockNode,
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(dockNodeAvatar.kernelId, 'codex');
        expect(
          find.descendant(
            of: dockNode,
            matching: find.text('gpt-5.4-codex · High'),
          ),
          findsOneWidget,
        );
        // Coordinator sent 1 @all broadcast.
        expect(find.text('@all 1'), findsOneWidget);

        // Header uses pure alpha EdgeFadeMask without a hard Divider or painted shadow bar.
        expect(find.byType(Divider), findsNothing);
        expect(find.byType(EdgeFadeMask), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-header-mask-shadow')),
          findsNothing,
        );
        // Floating zoom HUD sits outside EdgeFadeMask so edge fade never clips it.
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey('canvas-zoom-controls')),
            matching: find.byType(EdgeFadeMask),
          ),
          findsNothing,
        );

        // Agents and Activity tabs wrap scroll views in ScrollEdgeFade.
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
        await tester.pumpAndSettle();
        expect(find.byType(ScrollEdgeFade), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-tab-activity')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ScrollEdgeFade), findsAtLeastNWidgets(1));

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-tab-overview')),
        );
        await tester.pumpAndSettle();

        // Tapping a worker node opens its conversation.
        await tester.tap(dockNode);
        expect(opened.map((m) => m.name), ['dock-ui']);

        // Bottom timeline replay caption & playback scrubber are removed.
        expect(
          find.byKey(const ValueKey('graph-replay-caption')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('graph-replay-slider')), findsNothing);
        expect(find.byKey(const ValueKey('graph-replay-live')), findsNothing);
        expect(find.byKey(const ValueKey('graph-replay-play')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'large balanced graph focuses coordinator on first frame, pans to bottom off-screen workers, supports node drag & reset, and clamps pan bounds',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'graph-wide-pan');
        addTearDown(runtime.dispose);

        for (var i = 1; i <= 36; i++) {
          final name = 'w-${i.toString().padLeft(2, '0')}';
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'claude-code',
            model: 'claude-sonnet-4-6',
            brief: 'Worker $i',
          );
        }

        final opened = <OrchestratorMemberView>[];
        await tester.pumpWidget(
          _wrapPanel(
            width: 560,
            child: OrchestratorSidePanel(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await _settleDock(tester);

        final viewerFinder = find.byType(InteractiveViewer);
        final coordFinder = find.byKey(
          const ValueKey('graph-node-coordinator'),
        );
        // Historical archive orders newest-first in a balanced grid (4 cols x
        // 9 rows for 36 workers), so `w-34` sits near the top center beneath
        // the coordinator while earliest `w-01` sits at the bottom-right
        // corner off-screen.
        final centerTopWorkerFinder = find.byKey(
          const ValueKey('graph-node-w-34'),
        );
        final earliestWorkerFinder = find.byKey(
          const ValueKey('graph-node-w-01'),
        );

        final viewport = tester.getRect(viewerFinder);
        // Smart focus frames coordinator + top center rows at readable scale
        // while viewport-culling bottom off-screen nodes.
        expect(
          find.byKey(const ValueKey('canvas-zoom-fit-btn')),
          findsOneWidget,
        );
        final coordInit = tester.getRect(coordFinder);
        expect(coordInit.top, greaterThanOrEqualTo(viewport.top));
        expect(coordInit.bottom, lessThanOrEqualTo(viewport.bottom));
        expect(centerTopWorkerFinder, findsOneWidget);
        expect(earliestWorkerFinder, findsNothing);

        // Dragging a visible node moves it cleanly and Reset clears the offset.
        final coordDrag = await tester.startGesture(
          coordInit.center,
          kind: PointerDeviceKind.mouse,
        );
        await coordDrag.moveBy(const Offset(0, 10));
        await tester.pump();
        await coordDrag.moveBy(const Offset(0, 24));
        await tester.pump();
        await coordDrag.up();
        await tester.pumpAndSettle();
        expect(
          tester.getRect(coordFinder).center.dy,
          greaterThan(coordInit.center.dy + 12),
        );

        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(coordFinder).center.dy,
          closeTo(coordInit.center.dy, 0.5),
        );

        // Tap a top-tier worker to verify click-through opens its conversation.
        await tester.tapAt(tester.getRect(centerTopWorkerFinder).center);
        await tester.pump();
        expect(opened.map((m) => m.name), ['w-34']);

        // Pan toward the bottom-right corner from open canvas space (avoiding
        // cards that scroll past the pointer) to reach earliest worker `w-01`
        // and verify tight bottom pan clamping.
        Offset findOpenCanvasPoint() {
          final cardRects = [
            for (final element
                in find
                    .byWidgetPredicate(
                      (w) =>
                          w.key is ValueKey<String> &&
                          (w.key! as ValueKey<String>).value.startsWith(
                            'graph-node-',
                          ),
                    )
                    .evaluate())
              tester.getRect(find.byWidget(element.widget)),
          ];
          for (var y = viewport.top + 10; y < viewport.bottom - 10; y += 16) {
            for (var x = viewport.left + 10; x < viewport.right - 10; x += 24) {
              final pt = Offset(x, y);
              if (cardRects.every((r) => !r.inflate(4).contains(pt))) {
                return pt;
              }
            }
          }
          return Offset(viewport.left + 8, viewport.top + 8);
        }

        for (var i = 0; i < 4; i++) {
          await tester.dragFrom(
            findOpenCanvasPoint(),
            const Offset(-100, -260),
          );
          await tester.pumpAndSettle();
        }

        final earliestAfterPan = tester.getRect(earliestWorkerFinder);
        expect(earliestAfterPan.left, greaterThanOrEqualTo(viewport.left));
        expect(earliestAfterPan.right, lessThanOrEqualTo(viewport.right));
        expect(earliestAfterPan.top, greaterThanOrEqualTo(viewport.top));
        expect(earliestAfterPan.bottom, lessThanOrEqualTo(viewport.bottom));
        expect(
          viewport.bottom - earliestAfterPan.bottom,
          lessThanOrEqualTo(242.0),
        );

        // Off-screen node panned into view must remain tappable & draggable.
        final earlyDrag = await tester.startGesture(
          earliestAfterPan.center,
          kind: PointerDeviceKind.mouse,
        );
        await earlyDrag.moveBy(const Offset(10, 0));
        await tester.pump();
        await earlyDrag.moveBy(const Offset(24, 0));
        await tester.pump();
        await earlyDrag.up();
        await tester.pumpAndSettle();
        expect(
          tester.getRect(earliestWorkerFinder).center.dx,
          greaterThan(earliestAfterPan.center.dx + 12),
        );

        await tester.tapAt(tester.getRect(earliestWorkerFinder).center);
        await tester.pump();
        expect(opened.map((m) => m.name), ['w-34', 'w-01']);

        // Reset restores the top focused view (culling bottom w-01 again).
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();
        expect(earliestWorkerFinder, findsNothing);
        expect(coordFinder, findsOneWidget);

        // Overview Fit button reveals both top coordinator and bottom w-01 at once.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-fit-btn')));
        await tester.pumpAndSettle();
        expect(coordFinder, findsOneWidget);
        expect(earliestWorkerFinder, findsOneWidget);
      },
    );

    testWidgets(
      'small graph preserves +/-240 pan bounds and expands bounds for dragged nodes',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'graph-small-pan');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-alpha',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'Alpha task',
        );
        await runtime.recordSpawn(
          name: 'beta',
          sessionId: 'sid-beta',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'Beta task',
        );

        final opened = <OrchestratorMemberView>[];
        await tester.pumpWidget(
          _wrapPanel(
            width: 560,
            child: OrchestratorSidePanel(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await _settleDock(tester);

        final viewerFinder = find.byType(InteractiveViewer);
        final coordFinder = find.byKey(
          const ValueKey('graph-node-coordinator'),
        );
        final betaFinder = find.byKey(const ValueKey('graph-node-beta'));
        final viewport = tester.getRect(viewerFinder);
        final coordInit = tester.getRect(coordFinder);
        final panY = viewport.top + 12;

        expect(find.text('100%'), findsOneWidget);
        expect(coordInit.left, greaterThanOrEqualTo(viewport.left));

        // Panning far right clamps at exactly +240px around the viewport.
        for (var i = 0; i < 2; i++) {
          await tester.dragFrom(
            Offset(viewport.left + 20, panY),
            const Offset(360, 0),
          );
          await tester.pumpAndSettle();
        }
        expect(
          tester.getRect(coordFinder).left - coordInit.left,
          closeTo(240.0, 2.0),
        );

        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();

        // Panning far left clamps at exactly -240px around the viewport.
        for (var i = 0; i < 2; i++) {
          await tester.dragFrom(
            Offset(viewport.right - 20, panY),
            const Offset(-360, 0),
          );
          await tester.pumpAndSettle();
        }
        expect(
          tester.getRect(coordFinder).left - coordInit.left,
          closeTo(-240.0, 2.0),
        );

        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();

        // Dragging a node past the initial scene width expands sceneSize and
        // pan bounds so the moved node stays reachable and tappable.
        for (var step = 0; step < 2; step++) {
          final betaNow = tester.getRect(betaFinder);
          final drag = await tester.startGesture(
            betaNow.center,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveBy(const Offset(10, 0));
          await tester.pump();
          await drag.moveBy(const Offset(260, 0));
          await tester.pump();
          await drag.up();
          await tester.pumpAndSettle();

          await tester.dragFrom(
            Offset(viewport.right - 20, panY),
            const Offset(-260, 0),
          );
          await tester.pumpAndSettle();
        }

        final betaMoved = tester.getRect(betaFinder);
        expect(betaMoved.left, greaterThanOrEqualTo(viewport.left));
        expect(betaMoved.right, lessThanOrEqualTo(viewport.right));
        await tester.tapAt(betaMoved.center);
        await tester.pump();
        expect(opened.map((m) => m.name), ['beta']);
      },
    );
  });

  group('OrchestratorSidePanel narrow layout & pause UI removal', () {
    testWidgets(
      'at 280px minimum side panel width, all 3 tabs fit cleanly and zero pause/resume UI is rendered even when runtime has paused members',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'w1': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '构建中',
            ),
            'w2': const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'narrow-280');
        addTearDown(runtime.dispose);
        await runtime.setTitle('超长编排任务标题测试最小侧栏宽度');
        await runtime.recordSpawn(
          name: 'w1',
          sessionId: 'sid-w1',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'task 1',
        );
        await runtime.recordSpawn(
          name: 'w2',
          sessionId: 'sid-w2',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'task 2',
        );
        await runtime.postMessage(from: 'w1', text: '@w2 同步接口');
        await runtime.pauseMember('w2');
        await runtime.pauseMember(orchestratorCoordinatorName);
        runtime.recordStallAlert(
          OrchestratorStallAlert(
            seq: 3,
            reason: '短暂停滞',
            createdAt: DateTime.utc(2026, 12, 30, 10, 0),
          ),
        );

        await tester.pumpWidget(
          _wrapPanel(
            width: 280,
            height: 500,
            child: OrchestratorSidePanel(runtime: runtime),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);

        for (final key in const [
          'orchestrator-tab-overview',
          'orchestrator-tab-agents',
          'orchestrator-tab-activity',
        ]) {
          final finder = find.byKey(ValueKey(key));
          expect(finder, findsOneWidget, reason: 'missing $key at 280px');
          final rect = tester.getRect(finder);
          expect(
            rect.left,
            greaterThanOrEqualTo(0.0),
            reason: '$key clipped on left',
          );
          expect(
            rect.right,
            lessThanOrEqualTo(280.0 + 0.01),
            reason: '$key overflows 280px (right=${rect.right})',
          );
        }

        // Default Overview (Graph) tab omits pause icons / 已暂停 labels.
        expect(find.textContaining('已暂停'), findsNothing);
        expect(find.byIcon(Codicons.debugPause), findsNothing);

        // Switching to Agents tab also renders zero pause/resume controls,
        // paused rows, or 已暂停 labels.
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-agents')));
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-resume')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-member-pause-w1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-member-resume-w2')),
          findsNothing,
        );
        expect(find.textContaining('已暂停'), findsNothing);
        expect(find.text('恢复全部'), findsNothing);
        expect(find.text('暂停全部'), findsNothing);
      },
    );
  });

  group('State preservation across tab switches', () {
    testWidgets(
      'full-height side panel expands graph canvas beyond 208px without bottom replay bar',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'alice': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'bob': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'preserve-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'alice',
          sessionId: 'sid-alice',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '任务 A',
        );
        await runtime.recordSpawn(
          name: 'bob',
          sessionId: 'sid-bob',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '任务 B',
        );
        await runtime.postMessage(from: 'alice', text: '@bob 同步接口定义');
        await runtime.postMessage(from: 'bob', text: '@alice 收到，开始实现');

        await tester.pumpWidget(
          _wrapPanel(
            width: 560,
            height: 680,
            child: OrchestratorSidePanel(runtime: runtime),
          ),
        );
        await _settleDock(tester);

        // Default tab is 总览 (graph view) -> InteractiveViewer utilizes full side panel height (680 - 36px header = 644px).
        final viewerSize = tester.getSize(find.byType(InteractiveViewer));
        expect(viewerSize.height, greaterThan(550));
        expect(find.byKey(const ValueKey('graph-replay-slider')), findsNothing);
        expect(find.byKey(const ValueKey('graph-replay-live')), findsNothing);
      },
    );
  });

  group('OrchestratorBoardFeed circular scroll-to-bottom & auto-follow', () {
    testWidgets(
      'shows circular scroll-to-bottom button when scrolled up, re-anchors on reaching bottom, and auto-follows new posts',
      (tester) async {
        final baseTs = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final messages = <OrchestratorBoardMessage>[
          for (var i = 1; i <= 14; i++)
            OrchestratorBoardMessage(
              seq: i,
              ts: baseTs.add(Duration(seconds: i)),
              from: i.isOdd ? 'alice' : 'bob',
              text: '进度消息 #$i，内容足够长以保证列表可以滚动查看历史记录',
            ),
        ];

        Widget buildFeed(List<OrchestratorBoardMessage> list) {
          return MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 200,
                child: OrchestratorBoardFeed(
                  messages: list,
                  members: const [],
                  fillHeight: true,
                ),
              ),
            ),
          );
        }

        bool isJumpButtonVisible() {
          final op = tester.widget<AnimatedOpacity>(
            find.byKey(const ValueKey('board-jump-latest-opacity')),
          );
          final ign = tester.widget<IgnorePointer>(
            find.byKey(const ValueKey('board-jump-latest-ignore')),
          );
          return op.opacity == 1.0 && !ign.ignoring;
        }

        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();

        // Starts anchored at bottom with scroll-to-bottom button hidden.
        expect(isJumpButtonVisible(), isFalse);
        expect(find.byKey(const ValueKey('board-filter-all')), findsNothing);
        expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);

        // Scroll up to top -> circular scroll-to-bottom button appears.
        final scrollFinder = find.byKey(
          const ValueKey('orchestrator-board-scroll'),
        );
        final scrollView = tester.widget<BoxScrollView>(scrollFinder);
        scrollView.controller!.jumpTo(0);
        await tester.pumpAndSettle();
        expect(isJumpButtonVisible(), isTrue);

        // New message arriving while scrolled up does NOT yank scroll away from top.
        messages.add(
          OrchestratorBoardMessage(
            seq: 15,
            ts: baseTs.add(const Duration(seconds: 15)),
            from: 'bob',
            text: 'bob 新增消息 15',
          ),
        );
        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();
        expect(scrollView.controller!.position.pixels, lessThan(20));
        expect(isJumpButtonVisible(), isTrue);

        // Scrolling back down to bottom manually hides button and re-anchors!
        scrollView.controller!.jumpTo(
          scrollView.controller!.position.maxScrollExtent,
        );
        await tester.pumpAndSettle();
        expect(isJumpButtonVisible(), isFalse);

        // Next incoming message auto-scrolls to bottom automatically!
        messages.add(
          OrchestratorBoardMessage(
            seq: 16,
            ts: baseTs.add(const Duration(seconds: 16)),
            from: 'alice',
            text: 'alice 触底自动跟随消息 16',
          ),
        );
        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('board-msg-16')), findsOneWidget);
        expect(isJumpButtonVisible(), isFalse);

        // Scroll up again and tap the circular scroll-to-bottom button.
        scrollView.controller!.jumpTo(0);
        await tester.pumpAndSettle();
        expect(isJumpButtonVisible(), isTrue);
        await tester.tap(find.byKey(const ValueKey('board-jump-latest')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('board-msg-16')), findsOneWidget);
        expect(isJumpButtonVisible(), isFalse);
      },
    );
  });

  group('Kernel resolution & v2 Graph node states', () {
    test('resolveOrchestratorKernelId prioritizes plugin refs, custom model refs, and non-claude agents', () {
      expect(
        resolveOrchestratorKernelId(
          agent: 'codex',
          model: '@plugin:codex/gpt-5.4-codex',
        ),
        'codex',
      );
      expect(
        resolveOrchestratorKernelId(
          agent: 'claude-code',
          model: '@deepseek/deepseek-v4.1-flash',
        ),
        '@deepseek/deepseek-v4.1-flash',
      );
      expect(
        resolveOrchestratorKernelId(
          agent: 'antigravity',
          model: 'gemini-4-neon',
        ),
        'antigravity',
      );
      expect(
        resolveOrchestratorKernelId(
          agent: 'claude-code',
          model: 'claude-opus-4-6',
        ),
        'claude-opus-4-6',
      );
      expect(
        resolveOrchestratorKernelId(agent: 'claude-code', model: 'default'),
        'claude-code',
      );
    });

    testWidgets(
      'graph shows PixelLoader on working node and muted opacity without strikethrough on killed node',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 25, 11, 30, 0);
        final snapshot = OrchestratorSnapshot(
          title: 'Node states',
          head: 2,
          members: [
            OrchestratorMemberView(
              name: 'active-dev',
              agent: 'codex',
              model: '@plugin:codex/gpt-5.4-codex',
              effort: 'high',
              agentLabel: 'Codex',
              status: OrchestratorLiveStatus.working,
              currentActivity: '编码中',
            ),
            OrchestratorMemberView(
              name: 'retired-dev',
              agent: 'claude-code',
              model: 'claude-sonnet-4-6',
              agentLabel: 'Claude',
              status: OrchestratorLiveStatus.killed,
            ),
          ],
          messages: [
            OrchestratorBoardMessage(
              seq: 1,
              ts: ts,
              from: orchestratorCoordinatorName,
              text: '@active-dev 启动任务',
              mentions: const ['active-dev'],
              isBrief: true,
            ),
            OrchestratorBoardMessage(
              seq: 2,
              ts: ts.add(const Duration(seconds: 10)),
              from: 'retired-dev',
              text: '@指挥官 [done] 已交接',
              mentions: const [orchestratorCoordinatorName],
              isDone: true,
            ),
          ],
          edges: const [
            OrchestratorEdge(
              from: orchestratorCoordinatorName,
              to: 'active-dev',
              directCount: 1,
            ),
            OrchestratorEdge(
              from: 'retired-dev',
              to: orchestratorCoordinatorName,
              directCount: 1,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 520,
                height: 300,
                child: OrchestratorGraphView(
                  snapshot: snapshot,
                  coordinatorAgent: 'antigravity',
                  coordinatorModel: '@plugin:antigravity/gemini-4-neon',
                  coordinatorEffort: 'xhigh',
                  coordinatorStreaming: true,
                ),
              ),
            ),
          ),
        );
        await _settleDock(tester);

        final activeNode = find.byKey(const ValueKey('graph-node-active-dev'));
        final retiredNode = find.byKey(
          const ValueKey('graph-node-retired-dev'),
        );
        final coordNode = find.byKey(const ValueKey('graph-node-coordinator'));

        expect(
          find.descendant(of: activeNode, matching: find.byType(PixelLoader)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: coordNode, matching: find.byType(PixelLoader)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: retiredNode, matching: find.byType(PixelLoader)),
          findsNothing,
        );
        final retiredOpacity = tester.widget<Opacity>(
          find.descendant(of: retiredNode, matching: find.byType(Opacity)),
        );
        expect(retiredOpacity.opacity, lessThan(0.6));
        for (final text in tester.widgetList<Text>(
          find.descendant(of: retiredNode, matching: find.byType(Text)),
        )) {
          expect(text.style?.decoration, isNot(TextDecoration.lineThrough));
        }
      },
    );
  });

  group('Performance gating: ChatSession._orchestratorChanged & GraphView painter', () {
    test('ChatSession skips notifyListeners on pure live activity ticks and notifies on structural changes', () async {
      final kernel = _MinimalKernel();
      final host = _TestHostDelegate(
        probes: {
          'w1': const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: 1,
            currentActivity: 'reading file 1',
          ),
        },
      );
      final session = ChatSession(
        kernel: kernel.descriptor,
        kernels: [kernel.descriptor],
        orchestratorHost: host,
        orchestratorBoardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        historyCount: 0,
      );
      addTearDown(session.dispose);

      var sessionNotifications = 0;
      session.addListener(() => sessionNotifications++);

      // Structural change: enter orchestrator mode -> notifies.
      session.enterOrchestratorMode();
      expect(sessionNotifications, 1);

      // Structural change: spawn worker -> notifies.
      await session.orchestrator.recordSpawn(
        name: 'w1',
        sessionId: 'sid-w1',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'work',
      );
      final afterSpawn = sessionNotifications;
      expect(afterSpawn, greaterThan(1));

      // Pure streaming activity / step-count ticks -> MUST NOT notify ChatSession!
      for (var step = 2; step <= 10; step++) {
        host.setProbe(
          'w1',
          OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: true,
            stepsCount: step,
            currentActivity: 'streaming token batch $step',
          ),
        );
        session.orchestrator.notifyLiveChanged(structural: false);
      }
      expect(sessionNotifications, afterSpawn);

      // Status transition (working -> waiting) -> structural change, MUST notify!
      host.setProbe(
        'w1',
        const OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: false,
          stepsCount: 10,
          currentActivity: '',
        ),
      );
      session.orchestrator.notifyLiveChanged();
      expect(sessionNotifications, afterSpawn + 1);
    });

    testWidgets(
      'OrchestratorGraphView painter shouldRepaint compares edges and rects by value',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 25, 11, 0, 0);
        OrchestratorSnapshot makeSnap({
          required String activity,
          int replyCount = 1,
        }) {
          return OrchestratorSnapshot(
            title: 'Graph perf',
            head: 1 + replyCount,
            members: [
              OrchestratorMemberView(
                name: 'w1',
                agent: 'codex',
                agentLabel: 'Codex',
                status: OrchestratorLiveStatus.working,
                currentActivity: activity,
              ),
            ],
            messages: [
              OrchestratorBoardMessage(
                seq: 1,
                ts: ts,
                from: orchestratorCoordinatorName,
                text: '@w1 start',
                mentions: const ['w1'],
                isBrief: true,
              ),
              for (var i = 0; i < replyCount; i++)
                OrchestratorBoardMessage(
                  seq: 2 + i,
                  ts: ts.add(Duration(seconds: 5 + i)),
                  from: 'w1',
                  text: '@指挥官 progress ${i + 1}',
                  mentions: const [orchestratorCoordinatorName],
                ),
            ],
            edges: [
              const OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'w1',
                directCount: 1,
              ),
              OrchestratorEdge(
                from: 'w1',
                to: orchestratorCoordinatorName,
                directCount: replyCount,
              ),
            ],
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 280,
                child: OrchestratorGraphView(
                  snapshot: makeSnap(activity: 'step 1'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final painter1 = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-painter')),
            )
            .painter!;

        // Rebuild with a new snapshot whose edges/nodes geometry are identical.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 280,
                child: OrchestratorGraphView(
                  snapshot: makeSnap(activity: 'step 2'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final painter2 = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-painter')),
            )
            .painter!;

        expect(painter2.shouldRepaint(painter1), isFalse);

        // Updating edge counts changes painted edges -> shouldRepaint must be true.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 280,
                child: OrchestratorGraphView(
                  snapshot: makeSnap(activity: 'step 2', replyCount: 2),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final painter3 = tester
            .widget<CustomPaint>(
              find.byKey(const ValueKey('orchestrator-graph-painter')),
            )
            .painter!;
        expect(painter3.shouldRepaint(painter2), isTrue);
      },
    );

    testWidgets(
      'OrchestratorBoardFeed(fillHeight: true) degrades safely under unbounded vertical constraints',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 28, 10, 0);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: OrchestratorBoardFeed(
                  fillHeight: true,
                  messages: [
                    OrchestratorBoardMessage(
                      seq: 1,
                      ts: ts,
                      from: 'alice',
                      text: 'Unbounded scroll safety test',
                    ),
                  ],
                  members: const [],
                ),
              ),
            ),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Unbounded scroll safety test'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'standalone short board feed shrinks tightly when fillHeight is false',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 28, 10, 0);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 560,
                  child: OrchestratorBoardFeed(
                    messages: [
                      OrchestratorBoardMessage(
                        seq: 1,
                        ts: ts,
                        from: 'alice',
                        text: 'Single compact brief',
                      ),
                    ],
                    members: const [],
                  ),
                ),
              ),
            ),
          ),
        );
        await _settleDock(tester);

        final feedHeight = tester
            .getSize(find.byKey(const ValueKey('orchestrator-board-scroll')))
            .height;
        expect(feedHeight, lessThan(160));
      },
    );

    testWidgets(
      'shows coordinator quota/auth warning label in side panel header',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = OrchestratorRuntime(
          host: host,
          sessionId: 'panel-coord-block',
        )..enter();
        addTearDown(runtime.dispose);
        await runtime.recordSpawn(
          name: 'backend',
          sessionId: 's-be',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'Build API',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 560,
                height: 480,
                child: OrchestratorSidePanel(runtime: runtime),
              ),
            ),
          ),
        );
        await tester.pump();

        runtime.setCoordinatorBlock(
          OrchestratorCoordinatorBlock(
            kind: OrchestratorCoordinatorBlockKind.quota,
            reason: 'Individual quota reached',
            detectedAt: DateTime.utc(2026, 12, 28, 10, 0),
          ),
        );
        await tester.pump();
        expect(find.text('额度受限'), findsOneWidget);

        runtime.setCoordinatorBlock(
          OrchestratorCoordinatorBlock(
            kind: OrchestratorCoordinatorBlockKind.auth,
            reason: '401 Unauthorized',
            detectedAt: DateTime.utc(2026, 12, 28, 10, 0),
          ),
        );
        await tester.pump();
        expect(find.text('需登录'), findsOneWidget);
      },
    );

    testWidgets(
      'OrchestratorRunningBar shimmers running count label while workers run and keeps alert-only label static',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = OrchestratorRuntime(
          runtimeId: 'rt-running-shimmer',
          sessionId: 'coord-running-shimmer',
          host: host,
          boardStore: OrchestratorBoardStore(
            storage: MemoryOrchestratorBoardStorage(),
          ),
          clock: () => DateTime.utc(2026, 12, 30, 12, 0),
        );
        addTearDown(runtime.dispose);
        runtime.restoreEnabled(true);
        await runtime.setTitle('编排扫光验证');
        await runtime.recordSpawn(
          name: 'worker-1',
          sessionId: 's-w1',
          agent: 'antigravity',
          model: 'gemini-4-neon',
          brief: 'Build',
        );
        host.setProbe(
          'worker-1',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        );
        runtime.notifyLiveChanged();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 600,
                child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byWidgetPredicate(
            (w) =>
                w is ShimmerText &&
                w.key == const ValueKey('orchestrator-running-label'),
          ),
          findsOneWidget,
        );

        // When no worker is running (alert-only state), label stays static.
        host.setProbe(
          'worker-1',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        runtime.recordStallAlert(
          OrchestratorStallAlert(
            seq: 1,
            reason: '等待确认',
            createdAt: DateTime.utc(2026, 12, 30, 12, 1),
          ),
        );
        await tester.pump();
        expect(find.byType(ShimmerText), findsNothing);
        expect(
          find.byKey(const ValueKey('orchestrator-running-alert-label')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'OrchestratorRunningBar fills remaining badge slots up to maxVisibleIcons with dimmed inactive teammates and excludes killed members',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = OrchestratorRuntime(
          runtimeId: 'rt-inactive-badges',
          sessionId: 'coord-inactive-badges',
          host: host,
          boardStore: OrchestratorBoardStore(
            storage: MemoryOrchestratorBoardStorage(),
          ),
          clock: () => DateTime.utc(2026, 12, 30, 12, 0),
        );
        addTearDown(runtime.dispose);
        runtime.restoreEnabled(true);
        await runtime.setTitle('多成员堆叠展示');

        await runtime.recordSpawn(
          name: 'stopped-old',
          sessionId: 's-old',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'old',
        );
        await runtime.recordSpawn(
          name: 'stopped-new',
          sessionId: 's-new',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'new',
        );
        await runtime.recordSpawn(
          name: 'waiting-1',
          sessionId: 's-wait',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'wait',
        );
        await runtime.recordSpawn(
          name: 'killed-1',
          sessionId: 's-killed',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: 'killed',
        );
        await runtime.recordKill('killed-1', reason: 'done');
        await runtime.recordSpawn(
          name: 'active-1',
          sessionId: 's-act',
          agent: 'antigravity',
          model: 'gemini-4-neon',
          brief: 'active',
        );

        host.setProbe(
          'waiting-1',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
        );
        host.setProbe(
          'active-1',
          const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
        );
        runtime.notifyLiveChanged();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 600,
                child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
              ),
            ),
          ),
        );
        await _settleDock(tester);

        // 1 active + 1 waiting + 2 stopped (newest first) = 4 icons (<= 5),
        // killed excluded, and no "+N" overflow.
        final activeBadge = find.byKey(
          const ValueKey('orchestrator-running-badge-active-1'),
        );
        final waitingBadge = find.byKey(
          const ValueKey('orchestrator-running-badge-waiting-1'),
        );
        final stoppedNewBadge = find.byKey(
          const ValueKey('orchestrator-running-badge-stopped-new'),
        );
        final stoppedOldBadge = find.byKey(
          const ValueKey('orchestrator-running-badge-stopped-old'),
        );
        expect(activeBadge, findsOneWidget);
        expect(waitingBadge, findsOneWidget);
        expect(stoppedNewBadge, findsOneWidget);
        expect(stoppedOldBadge, findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-killed-1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );
        expect(find.text('正在运行 1'), findsOneWidget);

        // Active badge stays vivid (opacity 1.0), inactive teammates are dimmed (< 1.0).
        double opacityOf(Finder badge) => tester
            .widget<AnimatedOpacity>(
              find.descendant(
                of: badge,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity;
        expect(opacityOf(activeBadge), 1.0);
        expect(opacityOf(waitingBadge), lessThan(0.6));
        expect(opacityOf(stoppedNewBadge), lessThan(0.6));
        expect(opacityOf(stoppedOldBadge), lessThan(0.6));

        // Left-side 3D ticker falls back to active worker's brief first line
        // with DockBar.fontSize typography.
        expect(
          find.byKey(const ValueKey('orchestrator-running-ticker')),
          findsOneWidget,
        );
        final tickerText = tester.widget<Text>(
          find.byKey(const ValueKey('orchestrator-running-ticker-text')),
        );
        expect(tickerText.textSpan?.toPlainText(), 'active-1 · active');
        expect(tickerText.strutStyle?.fontSize, DockBar.fontSize);

        // Verify reverse z-order: index 0 (active-1) is painted last (top-most)
        // while trailing dimmed teammates sit underneath.
        final stack = tester.widget<Stack>(
          find.byKey(const ValueKey('orchestrator-running-icon-stack')),
        );
        expect(stack.children.map((w) => w.key).toList(), const [
          ValueKey('orchestrator-running-badge-stopped-old'),
          ValueKey('orchestrator-running-badge-stopped-new'),
          ValueKey('orchestrator-running-badge-waiting-1'),
          ValueKey('orchestrator-running-badge-active-1'),
        ]);
      },
    );

    test('computeOrchestratorVisibleIconCap adapts monotonically across widths, overflow cliff, title and warning budgets', () {
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 600,
          candidateCount: 0,
          totalMemberCount: 0,
          hasTitle: true,
          hasWarning: false,
          interactive: true,
        ),
        0,
      );
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: double.infinity,
          candidateCount: 15,
          totalMemberCount: 15,
          hasTitle: true,
          hasWarning: true,
          interactive: true,
        ),
        OrchestratorRunningBar.maxVisibleIcons,
      );
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 0,
          candidateCount: 5,
          totalMemberCount: 10,
          hasTitle: true,
          hasWarning: true,
          interactive: true,
        ),
        0,
      );

      // Wide container comfortably displays all 5 icons.
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 560,
          candidateCount: 5,
          totalMemberCount: 12,
          hasTitle: true,
          hasWarning: false,
          interactive: true,
        ),
        5,
      );

      // Monotonic non-decreasing across widths, hiding gracefully to 0 when
      // space is too tight for both ticker and badge stack.
      var prevCap = 0;
      for (final width in const [140.0, 220.0, 280.0, 320.0, 380.0, 520.0]) {
        final cap = computeOrchestratorVisibleIconCap(
          availableWidth: width,
          candidateCount: 5,
          totalMemberCount: 12,
          hasTitle: true,
          hasWarning: false,
          interactive: true,
        );
        expect(cap, greaterThanOrEqualTo(prevCap));
        expect(cap, inInclusiveRange(0, 5));
        prevCap = cap;
      }
      expect(prevCap, 5);

      // Overflow cliff check: when totalMemberCount exceeds cap, "+N" width
      // is accounted for so the row doesn't spill past availableWidth.
      final capWithoutOverflow = computeOrchestratorVisibleIconCap(
        availableWidth: 330,
        candidateCount: 5,
        totalMemberCount: 5,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
      );
      final capWithOverflow = computeOrchestratorVisibleIconCap(
        availableWidth: 330,
        candidateCount: 5,
        totalMemberCount: 6,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
      );
      expect(capWithoutOverflow, 5);
      expect(capWithOverflow, lessThan(capWithoutOverflow));

      // Higher textScale and multi-digit counts tighten or hide the badge stack
      // so the left ticker and right count never get squeezed.
      final capAt1x = computeOrchestratorVisibleIconCap(
        availableWidth: 300,
        candidateCount: 5,
        totalMemberCount: 8,
        runningCount: 2,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
        textScale: 1.0,
      );
      final capAt2x = computeOrchestratorVisibleIconCap(
        availableWidth: 300,
        candidateCount: 5,
        totalMemberCount: 8,
        runningCount: 2,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
        textScale: 2.0,
      );
      expect(capAt1x, greaterThan(0));
      expect(capAt2x, 0);

      final capSingleDigit = computeOrchestratorVisibleIconCap(
        availableWidth: 300,
        candidateCount: 5,
        totalMemberCount: 8,
        runningCount: 2,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
      );
      final capThreeDigits = computeOrchestratorVisibleIconCap(
        availableWidth: 300,
        candidateCount: 5,
        totalMemberCount: 104,
        runningCount: 104,
        hasTitle: true,
        hasWarning: false,
        interactive: true,
      );
      expect(capThreeDigits, lessThan(capSingleDigit));

      // Warning and ticker tighten the icon budget on mid-width containers.
      final capPlain = computeOrchestratorVisibleIconCap(
        availableWidth: 400,
        candidateCount: 5,
        totalMemberCount: 12,
        hasTitle: false,
        hasWarning: false,
        interactive: true,
      );
      final capWithTitleAndWarn = computeOrchestratorVisibleIconCap(
        availableWidth: 400,
        candidateCount: 5,
        totalMemberCount: 12,
        hasTitle: true,
        hasWarning: true,
        interactive: true,
      );
      expect(capWithTitleAndWarn, lessThan(capPlain));

      // Never invert width by dropping from 2 or 3 candidate icons to 1 icon +
      // "+1/+2" (returns all 2/3 when they fit, or hides completely to 0).
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 250,
          candidateCount: 2,
          totalMemberCount: 2,
          hasTitle: true,
          hasWarning: false,
          interactive: true,
        ),
        2,
      );
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 270,
          candidateCount: 3,
          totalMemberCount: 3,
          hasTitle: true,
          hasWarning: false,
          interactive: true,
        ),
        3,
      );
      expect(
        computeOrchestratorVisibleIconCap(
          availableWidth: 160,
          candidateCount: 2,
          totalMemberCount: 2,
          hasTitle: true,
          hasWarning: true,
          interactive: true,
        ),
        0,
      );
    });

    testWidgets(
      'OrchestratorRunningBar adapts icon count to width: caps at 5 with +N for remaining active teammates, compacts for warnings, and paints index 0 on top',
      (tester) async {
        final host = _TestHostDelegate();
        final runtime = _makeRuntime(host: host, sessionId: 'bar-responsive-1');
        addTearDown(runtime.dispose);
        await runtime.setTitle('自适应宽窄运行条测试');

        // 2 actively running + 10 waiting = 12 active teammates (capped at 5).
        for (var i = 1; i <= 2; i++) {
          final name = 'run-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: true),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: i == 1 ? 'antigravity' : 'claude-code',
            model: 'default',
            brief: 'active $i',
          );
        }
        for (var i = 1; i <= 10; i++) {
          final name = 'wait-$i';
          host.setProbe(
            name,
            const OrchestratorLiveProbe(isOpen: true, isStreaming: false),
          );
          await runtime.recordSpawn(
            name: name,
            sessionId: 'sid-$name',
            agent: 'codex',
            model: 'gpt-5.4-codex',
            brief: 'waiting $i',
          );
        }

        int badgeCount() => find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith(
                    'orchestrator-running-badge-',
                  ),
            )
            .evaluate()
            .length;

        // 1) Wide container (620px): 2 vivid running + 3 dimmed waiting = 5 badges + "+7".
        await tester.pumpWidget(
          _wrapBar(
            width: 620,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);
        expect(badgeCount(), 5);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsOneWidget,
        );
        expect(find.text('+7'), findsOneWidget);
        expect(find.text('正在运行 2'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-run-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-run-2')),
          findsOneWidget,
        );

        // Verify active badges are vivid (1.0) and trailing waiting badges are dimmed.
        double opacityOf(String name) => tester
            .widget<AnimatedOpacity>(
              find.descendant(
                of: find.byKey(ValueKey('orchestrator-running-badge-$name')),
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity;
        expect(opacityOf('run-1'), 1.0);
        expect(opacityOf('run-2'), 1.0);
        expect(opacityOf('wait-10'), lessThan(0.6));

        // Verify z-order: run-1 (index 0) is children.last (top-most), run-2 second from top.
        final wideStack = tester.widget<Stack>(
          find.byKey(const ValueKey('orchestrator-running-icon-stack')),
        );
        expect(wideStack.children.length, 5);
        expect(
          wideStack.children.last.key,
          const ValueKey('orchestrator-running-badge-run-1'),
        );
        expect(
          wideStack.children[wideStack.children.length - 2].key,
          const ValueKey('orchestrator-running-badge-run-2'),
        );

        // 2) Mid-narrow container (340px): trims dimmed teammates first and increases "+N" accordingly.
        await tester.pumpWidget(
          _wrapBar(
            width: 340,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);
        final count340 = badgeCount();
        expect(count340, lessThan(5));
        expect(count340, greaterThanOrEqualTo(2));
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-run-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-run-2')),
          findsOneWidget,
        );
        expect(find.text('+${12 - count340}'), findsOneWidget);

        // 3) Adding a warning at 440px tightens icon count further without overflow.
        host.setProbe(
          'wait-1',
          const OrchestratorLiveProbe(
            isOpen: true,
            isStreaming: false,
            failure: 'tool timeout',
          ),
        );
        runtime.notifyLiveChanged();
        await tester.pumpWidget(
          _wrapBar(
            width: 440,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);
        final count440WithWarning = badgeCount();
        expect(count440WithWarning, lessThan(5));
        expect(count440WithWarning, greaterThanOrEqualTo(1));
        expect(find.text('+${12 - count440WithWarning}'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-running-warning')),
          findsOneWidget,
        );
        expect(find.text('1 异常'), findsOneWidget);

        // 4) Very narrow width (220px): hides badge stack to preserve running count & ticker.
        await tester.pumpWidget(
          _wrapBar(
            width: 220,
            locale: const Locale('zh'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(tester.takeException(), isNull);
        expect(badgeCount(), 0);
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsNothing,
        );
        expect(find.text('正在运行 2'), findsOneWidget);
      },
    );
  });
}
