import 'dart:async';

import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart'
    show ChatKernelAvatar;
import 'package:baocode/chat/widgets/pixel_loader.dart';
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
    show OpticalControlSurface, OpticalRunningBorder;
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
    this.coordinatorWorking = false,
  }) : _mutableProbes = Map<String, OrchestratorLiveProbe>.of(
         probes ?? const {},
       );

  final Map<String, OrchestratorLiveProbe> _mutableProbes;
  ({String agentId, String modelId, String effort})? coordinatorDefaultsValue;
  bool coordinatorWorking;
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
        expect(find.byType(ClaudeColorLogo), findsOneWidget);
        expect(
          find.byWidgetPredicate((w) => w is BrandLogo && w.name == 'deepseek'),
          findsNothing,
        );
        expect(find.text('1 个在运行'), findsOneWidget);
        expect(find.text('重构编排器'), findsOneWidget);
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
      'stacks at most 4 circular kernel icons with +N overflow across zh/en/vi, narrow widths, and optical themes',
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

        // 6 running workers -> 4 circular icons + "+2" overflow + "6 个在运行".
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
          find.byKey(const ValueKey('orchestrator-running-badge-w-4')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-badge-w-5')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-running-overflow')),
          findsOneWidget,
        );
        expect(find.text('+2'), findsOneWidget);
        expect(find.text('6 个在运行'), findsOneWidget);

        // Verify EN and VI locales.
        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('en'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(find.text('+2'), findsOneWidget);
        expect(find.text('6 running'), findsOneWidget);

        await tester.pumpWidget(
          _wrapBar(
            locale: const Locale('vi'),
            child: OrchestratorRunningBar(runtime: runtime, onTap: () {}),
          ),
        );
        await _settleDock(tester);
        expect(find.text('+2'), findsOneWidget);
        expect(find.text('6 đang chạy'), findsOneWidget);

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
      '104 running workers renders 4 circular badges + +100 overflow + 104 个在运行 and skips rebuilds on pure live activity ticks',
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
        expect(badges, 4);
        expect(find.text('+100'), findsOneWidget);
        expect(find.text('104 个在运行'), findsOneWidget);

        // Pure live activity-text / step-count ticks MUST trigger ZERO
        // rebuilds of OrchestratorRunningBar.
        final buildsBefore = OrchestratorRunningBar.debugBuildCount;
        expect(buildsBefore, greaterThan(0));
        for (var tick = 2; tick <= 10; tick++) {
          host.setProbe(
            'w-1',
            OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: tick,
              currentActivity: 'step $tick',
            ),
          );
          runtime.notifyLiveChanged(structural: false);
        }
        await tester.pump();
        expect(OrchestratorRunningBar.debugBuildCount, buildsBefore);
        expect(find.text('+100'), findsOneWidget);
        expect(find.text('104 个在运行'), findsOneWidget);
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

        // Installed manifest icon (BrandPluginIcon('vercel')) rendered, NOT DeepSeek!
        expect(
          find.byWidgetPredicate((w) => w is BrandLogo && w.name == 'vercel'),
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
          expect(find.text('1 个在运行'), findsOneWidget);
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

  group('OrchestratorSidePanel tab persistence & Overview tab', () {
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
        find.byKey(const ValueKey('orchestrator-overview-scroll')),
        findsOneWidget,
      );

      // Switch session A to Board tab.
      await tester.tap(find.byKey(const ValueKey('orchestrator-tab-board')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-board-feed-view')),
        findsOneWidget,
      );

      // Switch to session B -> starts on Overview tab.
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

      // Switch back to session A -> remembered Board tab.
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
        var stopAllTapped = 0;
        final sessionKey = Object();

        await tester.pumpWidget(
          _wrapPanel(
            child: OrchestratorSidePanel(
              runtime: runtime,
              stateKey: sessionKey,
              onOpenMember: openedCallbacks.add,
              onStopAll: () => stopAllTapped += 1,
            ),
          ),
        );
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

        // Pause-all button fires onStopAll when runningCount > 0.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        expect(stopAllTapped, 1);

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

  group('OrchestratorSidePanel Board tab', () {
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

        // Switch to 消息板 tab.
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-board')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Filter chips rendered with real ChatKernelAvatar icons.
        expect(find.byKey(const ValueKey('board-filter-all')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('board-filter-core-bus')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('board-filter-dock-ui')),
          findsOneWidget,
        );
        final coreChipAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: find.byKey(const ValueKey('board-filter-core-bus')),
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(coreChipAvatar.kernelId, 'codex');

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

        // Filter to dock-ui only -> #1 (from 指挥官) hidden.
        final dockUiFilter = find.byKey(const ValueKey('board-filter-dock-ui'));
        await tester.ensureVisible(dockUiFilter);
        await tester.pumpAndSettle();
        await tester.tap(dockUiFilter);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('board-msg-1')), findsNothing);
        expect(find.byKey(const ValueKey('board-msg-10')), findsOneWidget);

        // Click #1 citation inside post #10 -> clears filter, reveals & highlights #1!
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

  group('OrchestratorSidePanel Graph tab & Replay scrubber', () {
    testWidgets(
      'renders nodes/edges, opens member on node tap, and replay scrubber steps cleanly without overflow',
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

        // Switch to 关系图 tab.
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
        await tester.pumpAndSettle();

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

        // Tapping a worker node opens its conversation.
        await tester.tap(dockNode);
        expect(opened.map((m) => m.name), ['dock-ui']);

        // Live counter shows 6/6.
        expect(find.text('6/6'), findsOneWidget);

        // Jump to start -> 0/6.
        await tester.tap(find.byKey(const ValueKey('graph-replay-start')));
        await tester.pump();
        expect(find.text('0/6'), findsOneWidget);
        expect(find.textContaining('起始状态'), findsOneWidget);

        // Step forward twice -> 2/6 (#2).
        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
        await tester.pump();
        expect(find.text('1/6'), findsOneWidget);
        expect(find.textContaining('#1'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
        await tester.pump();
        expect(find.text('2/6'), findsOneWidget);
        expect(find.textContaining('#2'), findsOneWidget);

        // Step back -> 1/6.
        await tester.tap(find.byKey(const ValueKey('graph-replay-prev')));
        await tester.pump();
        expect(find.text('1/6'), findsOneWidget);

        // Play advances timer and stops cleanly when Live is tapped.
        await tester.tap(find.byKey(const ValueKey('graph-replay-play')));
        await tester.pump(const Duration(milliseconds: 950));
        expect(find.text('2/6'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('graph-replay-live')));
        await tester.pumpAndSettle();
        expect(find.text('6/6'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'wide graph can pan to coordinator and rightmost worker and interact with off-screen nodes',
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

        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
        await _settleDock(tester);

        final viewerFinder = find.byType(InteractiveViewer);
        final coordFinder = find.byKey(
          const ValueKey('graph-node-coordinator'),
        );
        final firstWorkerFinder = find.byKey(const ValueKey('graph-node-w-01'));
        final lastWorkerFinder = find.byKey(const ValueKey('graph-node-w-36'));

        final viewport = tester.getRect(viewerFinder);
        // Wide graph clamps at 42% and starts centered; far-left coordinator
        // and far-right worker are viewport-culled while off-screen.
        expect(find.text('42%'), findsOneWidget);
        expect(coordFinder, findsNothing);
        expect(lastWorkerFinder, findsNothing);

        // Drag the top background strip rightward to reveal the far-left
        // coordinator and first worker column.
        final panY = viewport.top + 12;
        for (var i = 0; i < 3; i++) {
          await tester.dragFrom(
            Offset(viewport.left + 20, panY),
            const Offset(360, 0),
          );
          await tester.pumpAndSettle();
        }

        final coordAfterPan = tester.getRect(coordFinder);
        expect(coordAfterPan.left, greaterThanOrEqualTo(viewport.left));
        expect(coordAfterPan.right, lessThanOrEqualTo(viewport.right));
        expect(coordAfterPan.left - viewport.left, lessThanOrEqualTo(242.0));

        final firstAfterPan = tester.getRect(firstWorkerFinder);
        expect(firstAfterPan.left, greaterThanOrEqualTo(viewport.left));
        expect(firstAfterPan.right, lessThanOrEqualTo(viewport.right));

        // Nodes that started at negative x (outside the initial viewport) must
        // remain tappable and draggable once panned into view.
        final coordDrag = await tester.startGesture(
          coordAfterPan.center,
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
          greaterThan(coordAfterPan.center.dy + 12),
        );

        await tester.tapAt(firstAfterPan.center);
        await tester.pump();
        expect(opened.map((m) => m.name), ['w-01']);

        // Reset restores the centered default view (culling far-left
        // coordinator again) and clears node drag offsets.
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();
        expect(coordFinder, findsNothing);

        // Pan back left to verify coordinator's drag offset was cleared.
        for (var i = 0; i < 3; i++) {
          await tester.dragFrom(
            Offset(viewport.left + 20, panY),
            const Offset(360, 0),
          );
          await tester.pumpAndSettle();
        }
        expect(
          tester.getRect(coordFinder).center.dy,
          closeTo(coordAfterPan.center.dy, 0.5),
        );
        await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
        await tester.pumpAndSettle();

        // Drag leftward past the far-right column to verify both reachability
        // and tight right-hand clamping (no oversized blank space past it).
        for (var i = 0; i < 4; i++) {
          await tester.dragFrom(
            Offset(viewport.right - 20, panY),
            const Offset(-360, 0),
          );
          await tester.pumpAndSettle();
        }

        final lastAfterPan = tester.getRect(lastWorkerFinder);
        expect(lastAfterPan.left, greaterThanOrEqualTo(viewport.left));
        expect(lastAfterPan.right, lessThanOrEqualTo(viewport.right));
        expect(viewport.right - lastAfterPan.right, lessThanOrEqualTo(242.0));

        await tester.tapAt(lastAfterPan.center);
        await tester.pump();
        expect(opened.map((m) => m.name), ['w-01', 'w-36']);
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

        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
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

  group('OrchestratorSidePanel Pause & Resume controls', () {
    testWidgets(
      'at 280px minimum side panel width, all 3 tabs and pause controls fit within 280px and remain tappable',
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
          'orchestrator-tab-board',
          'orchestrator-tab-graph',
          'orchestrator-coordinator-pause',
          'orchestrator-dock-pause-all',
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

        // Verify buttons are genuinely hittable at 280px.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        await _settleDock(tester);
        expect(host.pausedMembers, ['w1', 'w2']);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
        );
        await _settleDock(tester);
        expect(host.pauseCoordinatorCalls, 1);
      },
    );
    testWidgets(
      'per-member inline pause/resume updates 已暂停 status without opening member conversation',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'builder': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              stepsCount: 4,
              currentActivity: '构建中',
            ),
            'idle-dev': const OrchestratorLiveProbe(
              isOpen: false,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'pause-member-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'builder',
          sessionId: 'sid-builder',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '构建任务',
        );
        await runtime.recordSpawn(
          name: 'idle-dev',
          sessionId: 'sid-idle',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '待恢复任务',
        );

        final opened = <OrchestratorMemberView>[];
        await tester.pumpWidget(
          _wrapPanel(
            child: OrchestratorSidePanel(
              runtime: runtime,
              onOpenMember: opened.add,
            ),
          ),
        );
        await _settleDock(tester);

        // Working member has inline pause; stopped unfinished member has inline resume.
        expect(
          find.byKey(const ValueKey('orchestrator-member-pause-builder')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-member-resume-idle-dev')),
          findsOneWidget,
        );

        // Tap inline pause on builder -> pauses builder without opening conversation.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-pause-builder')),
        );
        await _settleDock(tester);

        expect(opened, isEmpty);
        expect(host.pausedMembers, ['builder']);
        expect(runtime.snapshot.memberByNameOrSession('builder')?.paused, true);
        expect(find.text('已暂停'), findsOneWidget);
        expect(find.text('1 已暂停 · 2 成员'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('orchestrator-member-resume-builder')),
          findsOneWidget,
        );

        // Tap inline resume on builder -> resumes without opening conversation.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-member-resume-builder')),
        );
        await _settleDock(tester);

        expect(opened, isEmpty);
        expect(host.resumedMembers, ['builder']);
        expect(
          runtime.snapshot.memberByNameOrSession('builder')?.paused,
          false,
        );
        expect(find.text('已暂停'), findsNothing);
        expect(find.text('继续执行'), findsOneWidget);
      },
    );

    testWidgets(
      'pause-all / resume-all toggle and coordinator pause/resume controls work cleanly',
      (tester) async {
        final host = _TestHostDelegate(
          coordinatorDefaultsValue: (
            agentId: 'antigravity',
            modelId: '@plugin:antigravity/gemini-4-neon',
            effort: 'xhigh',
          ),
          coordinatorWorking: false,
          probes: {
            'fe': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '前端开发中',
            ),
            'be': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '后端开发中',
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'pause-all-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'fe',
          sessionId: 'sid-fe',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '前端实现',
        );
        await runtime.recordSpawn(
          name: 'be',
          sessionId: 'sid-be',
          agent: 'claude-code',
          model: 'claude-opus-4-6',
          brief: '后端实现',
        );

        await tester.pumpWidget(
          _wrapPanel(child: OrchestratorSidePanel(runtime: runtime)),
        );
        await _settleDock(tester);

        // Tab bar shows coordinator pause + 暂停全部 while running.
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
          findsOneWidget,
        );
        expect(find.text('暂停全部'), findsOneWidget);

        // Tap 暂停全部 -> pauses ONLY workers via pauseWorkers(), NEVER coordinator.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        await _settleDock(tester);

        expect(host.pauseCoordinatorCalls, 0);
        expect(host.pausedMembers, containsAll(['fe', 'be']));
        expect(runtime.snapshot.coordinatorPaused, false);
        expect(runtime.snapshot.pausedCount, 2);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsOneWidget,
        );
        expect(find.text('恢复全部'), findsOneWidget);

        // Tap 恢复全部 -> resumes ONLY paused workers, NEVER touching coordinator.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
        );
        await _settleDock(tester);

        expect(host.resumeCoordinatorCalls, 0);
        expect(host.resumedMembers, containsAll(['fe', 'be']));
        expect(runtime.snapshot.coordinatorPaused, false);
        expect(runtime.snapshot.pausedCount, 0);

        // Pause coordinator individually, then resume via inline coordinator row.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-coordinator-pause')),
        );
        await _settleDock(tester);
        expect(host.pauseCoordinatorCalls, 1);
        expect(runtime.snapshot.coordinatorPaused, true);
        final coordPausedRow = find.byKey(
          const ValueKey('orchestrator-coordinator-paused-row'),
        );
        expect(coordPausedRow, findsOneWidget);
        final coordPausedAvatar = tester.widget<ChatKernelAvatar>(
          find.descendant(
            of: coordPausedRow,
            matching: find.byType(ChatKernelAvatar),
          ),
        );
        expect(coordPausedAvatar.kernelId, 'antigravity');
        expect(coordPausedAvatar.outbound, isTrue);
        expect(
          find.descendant(
            of: coordPausedRow,
            matching: find.text('gemini-4-neon · XHigh'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-resume-inline')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-coordinator-resume-inline')),
        );
        await _settleDock(tester);
        expect(host.resumeCoordinatorCalls, 1);
        expect(runtime.snapshot.coordinatorPaused, false);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-paused-row')),
          findsNothing,
        );
      },
    );

    testWidgets(
      '恢复全部 is hidden when workers are merely waiting (not paused), and appears only when paused',
      (tester) async {
        final host = _TestHostDelegate(
          probes: {
            'alpha': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
            'beta': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: false,
            ),
          },
        );
        final runtime = _makeRuntime(host: host, sessionId: 'waiting-idle-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'alpha',
          sessionId: 'sid-alpha',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: '等待指令 A',
        );
        await runtime.recordSpawn(
          name: 'beta',
          sessionId: 'sid-beta',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '等待指令 B',
        );

        await tester.pumpWidget(
          _wrapPanel(child: OrchestratorSidePanel(runtime: runtime)),
        );
        await _settleDock(tester);

        // Both workers are merely waiting (unpaused): neither 暂停全部 nor 恢复全部 should appear.
        expect(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsNothing,
        );
        expect(find.text('恢复全部'), findsNothing);

        // Even if coordinator is paused, 恢复全部 (for workers) stays hidden; only 恢复主控 shows.
        await runtime.pauseMember(orchestratorCoordinatorName);
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-coordinator-resume')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsNothing,
        );

        // Pausing a worker makes 恢复全部 appear, and clicking it resumes ONLY the paused worker.
        await runtime.pauseMember('alpha');
        await _settleDock(tester);
        expect(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
          findsOneWidget,
        );
        expect(find.text('恢复全部'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-resume-all')),
        );
        await _settleDock(tester);
        expect(host.resumedMembers, ['alpha']);
        expect(host.resumeCoordinatorCalls, 0);
      },
    );

    testWidgets(
      'in-flight pending state prevents double-click and catches OrchestratorGateException with dismissible inline error',
      (tester) async {
        final gate = Completer<void>();
        final host = _TestHostDelegate(
          probes: {
            'worker': const OrchestratorLiveProbe(
              isOpen: true,
              isStreaming: true,
              currentActivity: '处理任务',
            ),
          },
        )..pauseGate = gate;
        final runtime = _makeRuntime(host: host, sessionId: 'pending-err-1');
        addTearDown(runtime.dispose);

        await runtime.recordSpawn(
          name: 'worker',
          sessionId: 'sid-worker',
          agent: 'codex',
          model: 'gpt-5.4-codex',
          brief: '执行构建',
        );

        await tester.pumpWidget(
          _wrapPanel(child: OrchestratorSidePanel(runtime: runtime)),
        );
        await _settleDock(tester);

        // First tap starts async pauseWorkers and enters pending state.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        await tester.pump();
        expect(host.pausedMembers, ['worker']);
        expect(find.byType(CircularProgressIndicator), findsWidgets);

        // Second tap while still pending must be ignored (no duplicate call).
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-dock-pause-all')),
        );
        await tester.pump();
        expect(host.pausedMembers, ['worker']);

        // Fail with OrchestratorGateException -> surfaced inline, no unhandled error.
        host.pauseError = const OrchestratorGateException(
          code: 'pause_blocked',
          message: '工作节点正在执行临界写入，暂不可暂停',
        );
        gate.complete();
        await _settleDock(tester);

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('orchestrator-control-error')),
          findsOneWidget,
        );
        expect(find.textContaining('工作节点正在执行临界写入，暂不可暂停'), findsOneWidget);

        // Dismiss inline error notice cleanly.
        await tester.tap(
          find.byKey(const ValueKey('orchestrator-control-error-dismiss')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('orchestrator-control-error')),
          findsNothing,
        );
      },
    );
  });

  group('State preservation across tab switches', () {
    testWidgets(
      'full-height side panel expands graph canvas beyond 208px and keeps Live active when clicking scrubber right edge',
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

        // Switch to 关系图 -> InteractiveViewer utilizes full side panel height (> 400px).
        await tester.tap(find.byKey(const ValueKey('orchestrator-tab-graph')));
        await _settleDock(tester);

        final viewerSize = tester.getSize(find.byType(InteractiveViewer));
        expect(viewerSize.height, greaterThan(400));

        // Tapping rightmost end of scrubber while in Live mode keeps Live active.
        final scrubberFinder = find.byKey(
          const ValueKey('graph-replay-slider'),
        );
        final livePillFinder = find.byKey(const ValueKey('graph-replay-live'));
        BoxDecoration liveDecoration() =>
            tester
                    .widget<Container>(
                      find
                          .descendant(
                            of: livePillFinder,
                            matching: find.byType(Container),
                          )
                          .first,
                    )
                    .decoration!
                as BoxDecoration;
        expect(liveDecoration().color, isNot(Colors.transparent));

        final scrubberRect = tester.getRect(scrubberFinder);
        await tester.tapAt(
          Offset(scrubberRect.right - 2, scrubberRect.center.dy),
        );
        await tester.pump();
        expect(liveDecoration().color, isNot(Colors.transparent));

        // Tapping left side enters replay mode cleanly and turns off Live.
        await tester.tapAt(
          Offset(scrubberRect.left + 2, scrubberRect.center.dy),
        );
        await tester.pump();
        expect(find.text('0/4'), findsOneWidget);
        expect(liveDecoration().color, Colors.transparent);
      },
    );
  });

  group('OrchestratorBoardFeed filtered unseen counter & scrollToBottom', () {
    testWidgets(
      'filtered unseen badge ignores other posters, resets on filter switch, and clears even when content does not overflow',
      (tester) async {
        final baseTs = DateTime.utc(2026, 12, 25, 10, 0, 0);
        final messages = <OrchestratorBoardMessage>[
          for (var i = 1; i <= 12; i++)
            OrchestratorBoardMessage(
              seq: i,
              ts: baseTs.add(Duration(seconds: i)),
              from: 'alice',
              text: 'alice 的进度消息 #$i，内容足够长以保证列表可以滚动查看历史记录',
            ),
          OrchestratorBoardMessage(
            seq: 13,
            ts: baseTs.add(const Duration(seconds: 13)),
            from: 'bob',
            text: 'bob 的单条消息',
          ),
        ];

        Widget buildFeed(List<OrchestratorBoardMessage> list) {
          return MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 200,
                child: OrchestratorBoardFeed(messages: list, members: const []),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();

        // Filter to alice and scroll to the very top (not at bottom).
        await tester.tap(find.byKey(const ValueKey('board-filter-alice')));
        await tester.pumpAndSettle();

        final scrollFinder = find.byKey(
          const ValueKey('orchestrator-board-scroll'),
        );
        final scrollState = tester.widget<BoxScrollView>(scrollFinder);
        scrollState.controller!.jumpTo(0);
        await tester.pumpAndSettle();

        // Jump-latest pill visible without unseen badge.
        expect(find.byKey(const ValueKey('board-jump-latest')), findsOneWidget);
        expect(find.text('最新'), findsOneWidget);

        // Bob posts twice while filtered to alice -> unseen badge MUST NOT inflate!
        messages.addAll([
          OrchestratorBoardMessage(
            seq: 14,
            ts: baseTs.add(const Duration(seconds: 14)),
            from: 'bob',
            text: 'bob 新增消息 14',
          ),
          OrchestratorBoardMessage(
            seq: 15,
            ts: baseTs.add(const Duration(seconds: 15)),
            from: 'bob',
            text: 'bob 新增消息 15',
          ),
        ]);
        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();
        expect(find.text('最新'), findsOneWidget);
        expect(find.textContaining('(+'), findsNothing);

        // Alice posts once -> unseen badge shows (+1).
        messages.add(
          OrchestratorBoardMessage(
            seq: 16,
            ts: baseTs.add(const Duration(seconds: 16)),
            from: 'alice',
            text: 'alice 新增消息 16',
          ),
        );
        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();
        expect(find.text('最新 (+1)'), findsOneWidget);

        // Switching filter to bob (only 3 messages, does not overflow) resets unseen count & hides pill.
        await tester.tap(find.byKey(const ValueKey('board-filter-bob')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('board-jump-latest')), findsNothing);
        expect(find.textContaining('(+'), findsNothing);

        // Verify tapping 最新 (+N) clears badge even if maxScrollExtent becomes <= 0.
        await tester.tap(find.byKey(const ValueKey('board-filter-alice')));
        await tester.pumpAndSettle();
        scrollState.controller!.jumpTo(0);
        await tester.pumpAndSettle();
        messages.add(
          OrchestratorBoardMessage(
            seq: 17,
            ts: baseTs.add(const Duration(seconds: 17)),
            from: 'alice',
            text: 'alice 新增消息 17',
          ),
        );
        await tester.pumpWidget(buildFeed(List.of(messages)));
        await tester.pumpAndSettle();
        expect(find.text('最新 (+1)'), findsOneWidget);

        // Shrink list to 1 message (maxScrollExtent <= 0) while keeping unseen state, then tap pill.
        final shortMessages = <OrchestratorBoardMessage>[
          messages.last,
          OrchestratorBoardMessage(
            seq: 18,
            ts: baseTs.add(const Duration(seconds: 18)),
            from: 'bob',
            text: 'bob 18',
          ),
        ];
        await tester.pumpWidget(buildFeed(shortMessages));
        await tester.pump();
        if (find
            .byKey(const ValueKey('board-jump-latest'))
            .evaluate()
            .isNotEmpty) {
          await tester.tap(find.byKey(const ValueKey('board-jump-latest')));
          await tester.pump();
        }
        expect(find.byKey(const ValueKey('board-jump-latest')), findsNothing);
        expect(find.textContaining('(+'), findsNothing);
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
        OrchestratorSnapshot makeSnap({required String activity}) {
          return OrchestratorSnapshot(
            title: 'Graph perf',
            head: 2,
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
              OrchestratorBoardMessage(
                seq: 2,
                ts: ts.add(const Duration(seconds: 5)),
                from: 'w1',
                text: '@指挥官 progress',
                mentions: const [orchestratorCoordinatorName],
              ),
            ],
            edges: const [
              OrchestratorEdge(
                from: orchestratorCoordinatorName,
                to: 'w1',
                directCount: 1,
              ),
              OrchestratorEdge(
                from: 'w1',
                to: orchestratorCoordinatorName,
                directCount: 1,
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

        // Switching to replay step 1 changes active edges -> shouldRepaint must be true.
        await tester.tap(find.byKey(const ValueKey('graph-replay-start')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('graph-replay-next')));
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
  });
}
