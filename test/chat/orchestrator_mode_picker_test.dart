import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/side_panel/side_panel_controller.dart';
import 'package:baocode/chat/side_panel/side_panel_view.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/orchestrator/ui/design_greeting_card.dart';
import 'package:baocode/orchestrator/ui/orchestrator_canvas.dart';
import 'package:baocode/orchestrator/ui/orchestrator_member_drawer.dart'
    show OrchestratorMemberStreamView;
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/thickness_border.dart';
import 'package:baocode/theme/theme_optical_widgets.dart';
import 'package:baocode/workspace/islands.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _ModelChoiceSource implements KernelChoiceSource {
  _ModelChoiceSource(this._kernel);

  final _FakeModelEffortKernel _kernel;

  @override
  List<KernelOption> get options => _FakeModelEffortKernel._modelOptions;

  @override
  String? get selected => _kernel._selectedModel;

  @override
  void select(String id) {
    _kernel._selectedModel = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }
}

class _EffortSetting implements ModelSetting {
  _EffortSetting(this._kernel);

  final _FakeModelEffortKernel _kernel;

  @override
  List<KernelOption> optionsFor(String model) =>
      _FakeModelEffortKernel._effortOptions;

  @override
  String? get selected => _kernel._selectedEffort;

  @override
  String? selectedFor(String model) => _kernel._selectedEffort;

  @override
  void select(String model, String id) {
    _kernel._selectedModel = model;
    _kernel._selectedEffort = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }

  @override
  bool get toggle => false;
}

class _FakeModelEffortKernel extends _FakeModeKernel
    implements SelectsModel, SelectsEffort {
  _FakeModelEffortKernel(super.descriptor);

  static const _modelOptions = [
    KernelOption('gemini-4-neon', 'Gemini Neon', Icons.auto_awesome, ''),
    KernelOption('claude-opus-4-6', 'Claude Opus 4.6', Icons.auto_awesome, ''),
  ];

  static const _effortOptions = [
    KernelOption('low', 'Low', Icons.tune, ''),
    KernelOption('medium', 'Medium', Icons.tune, ''),
    KernelOption('high', 'High', Icons.tune, ''),
    KernelOption('xhigh', 'XHigh', Icons.tune, ''),
  ];

  String _selectedModel = 'gemini-4-neon';
  String _selectedEffort = 'xhigh';

  @override
  late final KernelChoiceSource model = _ModelChoiceSource(this);

  @override
  late final ModelSetting effort = _EffortSetting(this);
}

class _ModeChoiceSource implements KernelChoiceSource {
  _ModeChoiceSource(this._kernel);

  final _FakeModeKernel _kernel;

  @override
  List<KernelOption> get options => _FakeModeKernel._modeOptions;

  @override
  String? get selected => _kernel._selectedMode;

  @override
  void select(String id) {
    _kernel._selectedMode = id;
    _kernel._events.add(KernelInfoChanged(++_kernel._seq));
  }
}

class _FakeModeKernel implements AgentKernel, SelectsMode {
  _FakeModeKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();
  final List<KernelTurn> sentTurns = [];
  int _seq = 0;
  String _selectedMode = 'agent';

  static const _modeOptions = [
    KernelOption(
      'agent',
      'Agent',
      Icons.all_inclusive_rounded,
      'Plan, edit and run code',
    ),
    KernelOption(
      'ask',
      'Ask',
      Icons.chat_bubble_outline_rounded,
      'Talk it through, suggest changes',
    ),
    KernelOption(
      'plan',
      'Plan',
      Icons.checklist_rounded,
      'Research and plan, then build',
    ),
  ];

  @override
  late final KernelChoiceSource mode = _ModeChoiceSource(this);

  String get currentModeId => _selectedMode;

  void startStreamingTurn(String turnId) {
    _events.add(TurnStarted(++_seq, turnId));
  }

  void endStreamingTurn(String turnId) {
    _events.add(TurnEnded(++_seq, turnId));
  }

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'fake-orch-session';

  bool autoEndTurn = true;

  void finishTurn(String turnId) {
    _events.add(TurnEnded(++_seq, turnId));
  }

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
    _events.add(ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)));
    if (autoEndTurn) {
      _events.add(TurnEnded(++_seq, turn.id));
    }
  }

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
  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => Future<void>.value();
}

class _RecordingHostDelegate extends NoopOrchestratorHostDelegate {
  final List<({String memberId, String from, String message, bool isUserDirect})>
  dispatched = [];
  final List<({String from, String message})> coordinatorDispatches = [];

  @override
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  }) async {
    dispatched.add((
      memberId: targetMember.id,
      from: from,
      message: message,
      isUserDirect: isUserDirect,
    ));
  }

  @override
  Future<void> dispatchToCoordinator({
    required String from,
    required String message,
  }) async {
    coordinatorDispatches.add((from: from, message: message));
  }
}

/// Non-noop host delegate simulating a live desktop `WorkspaceOrchestratorHost`.
class _LiveHostDelegate implements OrchestratorHostDelegate {
  _LiveHostDelegate({List<OrchestratorAgentOption>? agents})
    : _agents =
          agents ??
          const [
            OrchestratorAgentOption(
              id: 'claude-code',
              label: 'Claude Code',
              source: 'builtin',
              models: [
                OrchestratorModelOption(
                  id: 'claude-opus-4-6',
                  label: 'claude-opus-4-6',
                ),
              ],
            ),
            OrchestratorAgentOption(
              id: 'custom-acp',
              label: 'Live ACP',
              source: 'plugin',
              models: [
                OrchestratorModelOption(
                  id: 'live-acp-v1',
                  label: 'live-acp-v1',
                ),
              ],
            ),
          ];

  final List<OrchestratorAgentOption> _agents;

  @override
  void attachRuntime(OrchestratorRuntime runtime) {}

  @override
  void detachRuntime() {}

  @override
  List<OrchestratorAgentOption> listAvailableAgents() => _agents;

  @override
  Future<OrchestratorSpawnResult> spawnWorker({
    required OrchestratorMemberState member,
    required String brief,
    required bool isolateBranch,
  }) async => OrchestratorSpawnResult(threadId: 'live-${member.id}');

  @override
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  }) async {}

  @override
  Future<void> dispatchToCoordinator({
    required String from,
    required String message,
  }) async {}

  @override
  Future<String?> handoverMember({
    required OrchestratorMemberState member,
    required String newAgentId,
    required String newAgentLabel,
    required String newModel,
    required String handoverBrief,
  }) async => 'live-${member.id}-$newModel';

  @override
  Future<int> unmergedCommitCount(OrchestratorMemberState member) async => 0;

  @override
  Future<String> mergeMemberWorktree(OrchestratorMemberState member) async =>
      'Merged.';

  @override
  Future<void> stopMember(
    OrchestratorMemberState member, {
    bool force = false,
  }) async {}

  @override
  void stopAllMembers() {}

  @override
  Object? sessionForMember(String memberId) => null;

  @override
  Object? ensureMemberSession(OrchestratorMemberState member) => null;
}

Future<
  ({
    _FakeModeKernel kernel,
    ChatSession session,
    OrchestratorStore store,
    _RecordingHostDelegate host,
    List<FileOpenRequest> openedFiles,
  })
>
_pumpOrchestratorChat(
  WidgetTester tester, {
  Locale locale = const Locale('zh'),
  bool useNoopHost = true,
  OrchestratorHostDelegate? customHost,
  OrchestratorSessionStore? sessionStore,
  Widget? start,
}) async {
  tester.view.physicalSize = const Size(1100, 820);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  late _FakeModeKernel kernel;
  late final KernelDescriptor descriptor;
  descriptor = KernelDescriptor(
    id: 'fake-mode',
    label: 'Fake Mode',
    icon: Icons.auto_awesome_rounded,
    description: '',
    create: (_) => kernel = _FakeModeKernel(descriptor),
  );

  final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
  addTearDown(store.dispose);
  final host = _RecordingHostDelegate();
  final session = ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: const KernelContext(cwd: '/workspace/baocode'),
    historyCount: 0,
    orchestratorStore: store,
    orchestratorSessionStore:
        sessionStore ??
        OrchestratorSessionStore(storage: MemoryOrchestratorSessionStorage()),
    orchestratorHost:
        customHost ??
        (useNoopHost ? const NoopOrchestratorHostDelegate() : host),
  );
  addTearDown(session.dispose);

  final openedFiles = <FileOpenRequest>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChatScreen(
        session: session,
        embedded: true,
        start: start,
        fileLinks: FileLinkTarget(open: openedFiles.add),
      ),
    ),
  );
  await tester.pumpAndSettle();

  return (
    kernel: kernel,
    session: session,
    store: store,
    host: host,
    openedFiles: openedFiles,
  );
}

Finder _composerEditor() => find.descendant(
  of: find.byType(ChatComposer),
  matching: find.byType(MarkdownEditor),
);

ComposerController _composerController(WidgetTester tester) =>
    tester.widget<MarkdownEditor>(_composerEditor()).controller
        as ComposerController;

Future<void> _setComposerText(WidgetTester tester, String text) async {
  final controller = _composerController(tester);
  controller.replace(
    0,
    controller.length,
    text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  await tester.pump();
}

Future<void> _openModeMenu(WidgetTester tester) async {
  await tester.tap(find.byType(ComposerPicker).first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'mode dropdown lists built-in modes, saved orchestrator modes with inline edit, and create action (zh & en)',
    (tester) async {
      await _pumpOrchestratorChat(tester, locale: const Locale('zh'));
      await _openModeMenu(tester);

      expect(find.text('Agent'), findsWidgets);
      expect(find.text('Ask'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      expect(find.text('已保存的编排模式'), findsOneWidget);
      expect(find.text('2 个'), findsOneWidget);
      expect(find.text('自定义编排器'), findsOneWidget);
      expect(find.text('Codex 开发 · Gemini 审码'), findsOneWidget);
      expect(find.text('写测分离'), findsOneWidget);
      // Inline "编辑" and "删除" buttons stay hidden until hovering a saved mode row.
      expect(find.text('编辑'), findsNothing);
      expect(find.text('删除'), findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('自定义编排器')));
      await tester.pump();
      expect(find.text('编辑'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(find.text('编辑'), findsNothing);
      expect(find.text('删除'), findsNothing);
      expect(find.text('新建编排模式…'), findsOneWidget);
      expect(find.text('AI 对话生成'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // English localization parity.
      await _pumpOrchestratorChat(tester, locale: const Locale('en'));
      await _openModeMenu(tester);

      expect(find.text('Saved orchestrator modes'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      await mouse.moveTo(tester.getCenter(find.text('自定义编排器')));
      await tester.pump();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
      expect(find.text('New orchestrator mode…'), findsOneWidget);
      expect(find.text('AI chat'), findsNothing);
    },
  );

  testWidgets(
    'selecting a saved orchestrator mode updates the single mode pill directly and keeps kernel in Agent mode',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester);
      final initialPickerCount = find
          .byType(ComposerPicker)
          .evaluate()
          .length;

      // Switch built-in kernel mode to Plan first.
      await _openModeMenu(tester);
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();
      expect(env.kernel.currentModeId, 'plan');

      // Select saved orchestrator mode.
      await _openModeMenu(tester);
      await tester.tap(find.text('自定义编排器'));
      await tester.pumpAndSettle();

      // No extra stacked capsule next to the mode pill.
      expect(find.byType(ComposerPicker), findsNWidgets(initialPickerCount));
      final modePill = find.byType(ComposerPicker).first;
      expect(
        find.descendant(of: modePill, matching: find.text('自定义编排器')),
        findsOneWidget,
      );
      expect(env.session.activeOrchestratorMode?.id, 'custom-default');
      // Underlying kernel stayed/switched to executable Agent mode.
      expect(env.kernel.currentModeId, 'agent');

      // Selecting a saved mode opens the top topology dock immediately (always
      // open while active, no collapse toggle).
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);

      // Sending a normal message attaches strong activeModeSystemNote as the
      // final trailing note (right before the user prompt) AND auto-expands
      // the top dock into Live Mode ("分析拆活中") while the turn runs.
      env.kernel.autoEndTurn = false;
      await _setComposerText(tester, '给登录页加上手机号登录');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(env.kernel.sentTurns, hasLength(1));
      expect(
        env.kernel.sentTurns.single.notes.last,
        contains('Active BaoCode Orchestrator Mode: "自定义编排器"'),
      );
      expect(
        env.kernel.sentTurns.single.notes.last,
        contains('mcp__baocode__orchestrator_spawn'),
      );
      expect(env.session.orchestrator.phase, OrchestratorPhase.running);
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(find.textContaining('分析拆活：给登录页加上手机号登录'), findsWidgets);

      // If a turn finishes without spawning any members, coordinator cleanly
      // returns to standby instead of staying stuck on "分析拆活中".
      env.kernel.finishTurn(env.kernel.sentTurns.single.id);
      await tester.pumpAndSettle();
      expect(env.session.orchestrator.phase, OrchestratorPhase.idle);
      env.kernel.autoEndTurn = true;

      // Switching back to Ask clears the orchestrator mode AND genuinely exits
      // the top dock back to regular chat!
      await _openModeMenu(tester);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(env.session.activeOrchestratorMode, isNull);
      expect(env.kernel.currentModeId, 'ask');
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-collapsed')),
        findsNothing,
      );
      expect(
        find.descendant(of: modePill, matching: find.text('Ask')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'conversational mode design flow runs in-chat with zero modal dialogs, updates live blueprint, and saves to mode dropdown',
    (tester) async {
      final env = await _pumpOrchestratorChat(
        tester,
        start: const Text('Empty Start Placeholder'),
      );

      // Click "新建编排模式…" in the mode dropdown.
      await _openModeMenu(tester);
      await tester.tap(find.text('新建编排模式…'));
      await tester.pumpAndSettle();

      // Zero popup modal dialogs.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(env.session.isDesigningOrchestrator, isTrue);

      // Isolated Design Studio overlay covers the pane with zero modal dialogs
      // and never pollutes the underlying business conversation.
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );
      final modePill = find.byType(ComposerPicker).first;
      expect(
        find.descendant(of: modePill, matching: find.text('设计编排模式')),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorDesignGreetingCard), findsNothing);
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.byType(OrchestratorDotGridBackdrop), findsOneWidget);
      // Zero cluttered status/operation/zoom toolbars on the canvas.
      expect(find.byKey(const ValueKey('canvas-rules-btn')), findsNothing);
      expect(find.byKey(const ValueKey('canvas-zoom-in')), findsNothing);
      expect(find.byKey(const ValueKey('canvas-stream-toggle-btn')), findsNothing);

      // User describes their own workflow directly inside the isolated Design Studio.
      await _setComposerText(
        tester,
        '写 Flutter 和后端接口，Claude 写 UI、Codex 写后端，最后 Gemini 严审并跑测试',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      // Zero design messages leaked into the business conversation!
      expect(env.session.itemCount, 0);
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);
      expect(find.text('前端界面'), findsOneWidget);
      expect(find.text('后端接口'), findsOneWidget);

      // Clicking a node on the canvas opens its FloatDOM popover (zero inline box expansion).
      final firstRoleId = env.session.orchestrator.draft!.mode.roles.first.id;
      await tester.tap(find.byKey(ValueKey('canvas-node-$firstRoleId')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('float-editor-$firstRoleId')), findsOneWidget);
      expect(find.byType(DropdownButton<String>), findsNothing);

      // Edit role name inside FloatDOM popover.
      await tester.enterText(
        find.byKey(ValueKey('float-role-name-$firstRoleId')),
        '前端 UI',
      );
      await tester.pump();
      expect(env.session.orchestrator.draft!.mode.roles.first.name, '前端 UI');

      // Refine conversationally via the design composer: canvas nodes update live.
      await tester.tap(_composerEditor());
      await tester.pump();
      await _setComposerText(tester, '把审查换成 Opus');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(
        env.session.orchestrator.draft?.mode.verifyRoles.first.model,
        contains('opus'),
      );
      expect(env.session.itemCount, 0);

      // Editing mode exposes minimal `取消` + `保存并启用` actions.
      expect(
        find.byKey(const ValueKey('canvas-cancel-design-btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('canvas-exit-orchestrator-btn')),
        findsNothing,
      );

      // One-click "保存并启用" saves to store, closes the isolated Design Studio
      // cleanly, and docks the saved mode collapsed at the top in standby!
      await tester.tap(find.byKey(const ValueKey('canvas-save-btn')));
      await tester.pumpAndSettle();
      expect(env.store.modes.length, 3);
      expect(env.session.isDesigningOrchestrator, isFalse);
      expect(env.session.activeOrchestratorMode?.name, '全栈稳健队');
      expect(env.session.itemCount, 0);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('canvas-save-btn')), findsNothing);
      expect(
        find.byKey(const ValueKey('canvas-exit-orchestrator-btn')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: modePill, matching: find.text('全栈稳健队')),
        findsOneWidget,
      );

      // Standby topology stays open directly; redundant `收起`/`编辑` buttons
      // are omitted from the right header bar.
      expect(find.byKey(const ValueKey('orchestrator-dock-toggle-btn')), findsNothing);
      expect(find.byKey(const ValueKey('orchestrator-dock-edit-btn')), findsNothing);
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);

      // Clicking `×` genuinely exits the top dock back to normal chat!
      await tester.tap(find.byKey(const ValueKey('canvas-exit-orchestrator-btn')));
      await tester.pumpAndSettle();
      expect(env.session.activeOrchestratorMode, isNull);
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-collapsed')),
        findsNothing,
      );

      // Re-open mode dropdown and confirm saved count updated to 3 + inline edit works.
      await _openModeMenu(tester);
      expect(find.text('3 个'), findsOneWidget);
      expect(find.text('全栈稳健队'), findsWidgets);

      // Hover the first saved mode ("自定义编排器") to reveal inline "编辑", then tap it.
      expect(find.text('编辑'), findsNothing);
      final editHover = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await editHover.addPointer(location: Offset.zero);
      addTearDown(editHover.removePointer);
      await editHover.moveTo(tester.getCenter(find.text('自定义编排器')));
      await tester.pump();
      expect(find.text('编辑'), findsOneWidget);
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(env.session.isDesigningOrchestrator, isTrue);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );
      expect(env.session.orchestrator.draft?.mode.id, 'custom-default');
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);

      // Clicking `取消` exits design overlay cleanly without saving.
      await tester.tap(find.byKey(const ValueKey('canvas-cancel-design-btn')));
      await tester.pumpAndSettle();
      expect(env.session.isDesigningOrchestrator, isFalse);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
    },
  );

  testWidgets(
    'chrome-free infinite canvas pairs full-bleed dot grid with fixed resizable dialogue stream, FloatDOM actions & member drawer takeover',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester, useNoopHost: false);
      final runtime = env.session.orchestrator;
      final mode = env.store.byId(OrchestratorStore.customDefaultId)!;
      env.session.selectOrchestratorMode(mode);

      // Publish contract + spawn active team members + peer message + decision.
      runtime.publishContract(
        OrchestratorContract(
          id: 'c1',
          modeName: mode.name,
          title: '开局分工契约',
          coordinatorLabel: 'Claude Code · claude-opus-4-6',
          createdAt: DateTime(2026, 12, 24, 15, 18),
          entries: const [
            OrchestratorContractEntry(
              memberId: 'fe',
              roleName: '前端开发',
              scopeSummary: '登录页与倒计时',
              filesOwned: ['lib/auth/login_phone_view.dart'],
              agentLabel: 'Claude Code',
              model: 'claude-sonnet-4-6',
            ),
            OrchestratorContractEntry(
              memberId: 'be',
              roleName: '后端开发',
              scopeSummary: '发码与频控',
              filesOwned: ['lib/auth/sms_service.dart'],
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );

      await runtime.spawnMember(
        id: 'fe',
        name: '前端开发',
        role: '前端开发',
        agentId: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: '实现手机号登录页',
        filesOwned: const ['lib/auth/login_phone_view.dart'],
      );
      await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '后端开发',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: '实现发码与频控',
        filesOwned: const ['lib/auth/sms_service.dart'],
        fallback: const OrchestratorFallback(
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-sonnet-4-6',
        ),
      );

      runtime.updateMemberActivity(
        'be',
        currentActivity: '编辑 lib/auth/sms_service.dart',
      );
      runtime.postMessage(
        from: '前端开发',
        to: '后端开发',
        kind: OrchestratorBoardPostKind.handoff,
        body: '登录页已完成，请核对 `RATE_LIMITED` 错误码。',
        files: const [
          OrchestratorFileRef(
            path: 'lib/auth/login_phone_view.dart',
            added: 118,
            removed: 9,
          ),
        ],
      );

      final decision = runtime.requestDecision(
        title: '需要你拍板',
        topic: '短信防刷策略',
        question: '短信频控按哪种口径做？',
        requestedBy: '审查',
        waitingMembers: const ['后端开发'],
        options: const [
          OrchestratorDecisionOption(
            id: 'phone_and_ip',
            label: '手机号 60s + 同 IP 每分钟 10 次',
            recommended: true,
          ),
          OrchestratorDecisionOption(
            id: 'phone_only',
            label: '仅按手机号 60s 一次',
          ),
        ],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      // 1) Top collapsible dock auto-expands for live war-room while main
      // ChatHistoryView remains the primary Expanded hero below!
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.byType(OrchestratorDotGridBackdrop), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-node-leader')), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-member-node-fe')), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-member-node-be')), findsOneWidget);
      expect(find.text('编辑 lib/auth/sms_service.dart'), findsOneWidget);
      expect(
        find.byKey(ValueKey('canvas-inline-decision-${decision.id}')),
        findsOneWidget,
      );

      final dockCanvas = find.byKey(
        const ValueKey('orchestrator-top-dock-canvas'),
      );
      final resizeHandle = find.byKey(
        const ValueKey('orchestrator-dock-resize-handle'),
      );
      final historyView = find.byType(ChatHistoryView);
      expect(dockCanvas, findsOneWidget);
      expect(resizeHandle, findsOneWidget);
      expect(historyView, findsOneWidget);

      // Primary conversation stream holds the larger vertical share below the top dock.
      expect(
        tester.getSize(historyView).height,
        greaterThan(tester.getSize(dockCanvas).height),
      );

      // Dragging the top dock's bottom divider downward increases the top canvas height!
      final beforeHeight = tester.getSize(dockCanvas).height;
      await tester.drag(resizeHandle, const Offset(0, 72));
      await tester.pump(const Duration(milliseconds: 220));
      final afterHeight = tester.getSize(dockCanvas).height;
      expect(afterHeight, greaterThan(beforeHeight + 40));

      // Top dock stays always open (no collapse/edit buttons in header);
      // clicking the mode title in live mode never collapses the canvas.
      expect(
        find.byKey(const ValueKey('orchestrator-dock-toggle-btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-dock-edit-btn')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('orchestrator-header-capsule')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(tester.getSize(dockCanvas).height, closeTo(afterHeight, 2));

      // 2) Direct @member reply works EVEN while coordinator is streaming and
      // records an objective human_intervention event!
      env.kernel.startStreamingTurn('coord-turn-1');
      await tester.pump();
      expect(env.session.isStreaming, isTrue);

      await _setComposerText(tester, '@后端开发 顺便补一下并发单测');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 220));

      expect(env.kernel.sentTurns, isEmpty);
      expect(
        env.host.dispatched.any(
          (d) =>
              d.memberId == 'be' &&
              d.isUserDirect &&
              d.message == '顺便补一下并发单测',
        ),
        isTrue,
      );
      expect(
        runtime.board.any(
          (p) =>
              p.kind == OrchestratorBoardPostKind.humanIntervention &&
              p.body == '顺便补一下并发单测',
        ),
        isTrue,
      );

      // 3) Clicking member node '后端开发' keeps the live top dock visible AND
      // switches the Expanded bottom stream & composer straight to '后端开发'!
      await tester.tap(find.byKey(const ValueKey('canvas-member-node-be')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.byType(OrchestratorMemberStreamView), findsOneWidget);
      expect(
        find.byKey(const ValueKey('orchestrator-return-coordinator-btn')),
        findsOneWidget,
      );

      // Typing & pressing Enter in the SAME bottom composer (even while coordinator
      // is STILL streaming!) talks directly to '后端开发' and broadcasts objectively!
      await _setComposerText(tester, '加上限流日志');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        env.host.dispatched.any(
          (d) =>
              d.memberId == 'be' &&
              d.isUserDirect &&
              d.message == '加上限流日志',
        ),
        isTrue,
      );
      expect(
        env.host.coordinatorDispatches.any(
          (d) => d.message.contains('人工介入') && d.message.contains('加上限流日志'),
        ),
        isTrue,
      );

      env.kernel.endStreamingTurn('coord-turn-1');
      await tester.pump(const Duration(milliseconds: 100));

      // Clicking the '指挥官' node switches the Expanded bottom stream & composer
      // smoothly back to the main coordinator conversation!
      await tester.tap(find.byKey(const ValueKey('canvas-node-leader')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byType(OrchestratorMemberStreamView), findsNothing);
      expect(
        find.byKey(const ValueKey('orchestrator-return-coordinator-btn')),
        findsNothing,
      );
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);

      // 4) Opening FloatDOM action menu on node 'be' -> switch to fallback model.
      await tester.tap(find.byKey(const ValueKey('canvas-member-menu-be')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const ValueKey('float-member-actions-be')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('float-fallback-be')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(runtime.memberByIdOrName('be')!.failedOverFrom, 'gpt-5.4-codex');
      expect(find.textContaining('(替补)'), findsOneWidget);

      // 5) Resolving pending decision directly from the live canvas node works cleanly!
      await tester.tap(
        find.byKey(const ValueKey('canvas-decision-opt-phone_and_ip')),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(runtime.decisions.single.id, decision.id);
      expect(runtime.decisions.single.isResolved, isTrue);
      expect(runtime.decisions.single.resolvedOptionId, 'phone_and_ip');

      // 6) Fixed dialogue stream directly renders peer messages & file diff pills.
      final historyScroll = find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Scrollable &&
              (w.axisDirection == AxisDirection.down ||
                  w.axisDirection == AxisDirection.up),
        ),
      );
      for (final el in historyScroll.evaluate()) {
        final pos = (el as StatefulElement).state as ScrollableState;
        pos.position.jumpTo(pos.position.minScrollExtent);
      }
      await tester.pump(const Duration(milliseconds: 220));

      // Expand the coalesced peer group (when 2+ consecutive posts exist) and
      // then the individual peer row to reveal its file diff pill.
      final peerGroupHeader = find.byKey(const ValueKey('peer-group-header-1'));
      if (peerGroupHeader.evaluate().isNotEmpty) {
        await tester.ensureVisible(peerGroupHeader);
        await tester.tap(peerGroupHeader);
        await tester.pump(const Duration(milliseconds: 220));
      }
      final peerHeader = find.byKey(const ValueKey('peer-header-1'));
      await tester.ensureVisible(peerHeader);
      await tester.tap(peerHeader);
      await tester.pump(const Duration(milliseconds: 220));

      final filePill = find.textContaining('lib/auth/login_phone_view.dart');
      await tester.ensureVisible(filePill.last);
      await tester.tap(filePill.last);
      await tester.pump();
      expect(env.openedFiles, isNotEmpty);
      expect(env.openedFiles.last.diff, isTrue);
      expect(
        env.openedFiles.last.path,
        endsWith('lib/auth/login_phone_view.dart'),
      );

      // 7) Stop member via FloatDOM menu.
      await tester.tap(find.byKey(const ValueKey('canvas-member-menu-be')));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.tap(find.byKey(const ValueKey('float-stop-be')));
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        runtime.memberByIdOrName('be')!.status,
        OrchestratorMemberStatus.killed,
      );

      // 8) Typing "@" opens member completion menu with orchestrator members.
      await tester.tap(_composerEditor());
      await tester.pump();
      await _setComposerText(tester, '@');
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('@前端开发'), findsWidgets);
      await _setComposerText(tester, '');

      // 9) Completing the run automatically retires the top dock cleanly (like
      // background tasks finishing) and lets the user reopen that archived
      // topology on demand from the delivery card (`历史回看 · 关闭`)!
      await runtime.controlMember(
        memberId: 'fe',
        action: OrchestratorControlAction.kill,
        force: true,
      );
      final delivery = runtime.completeRun(
        headline: '手机号登录已完成交付',
        highlights: const ['短信防刷与单测全绿'],
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-collapsed')),
        findsNothing,
      );

      final deliveryHeader = find.byKey(
        ValueKey('delivery-header-${delivery.id}'),
      );
      await tester.ensureVisible(deliveryHeader);
      await tester.tap(deliveryHeader);
      await tester.pumpAndSettle();

      final inspectBtn = find.byKey(
        ValueKey('delivery-inspect-topology-${delivery.id}'),
      );
      await tester.ensureVisible(inspectBtn);
      await tester.tap(inspectBtn);
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.textContaining('历史回看'), findsOneWidget);

      // Clicking an archived member node shows its archived stream read-only.
      await tester.tap(find.byKey(const ValueKey('canvas-member-node-fe')));
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorMemberStreamView), findsOneWidget);

      // Closing replay retires the top dock cleanly back to normal history.
      await tester.tap(
        find.byKey(const ValueKey('orchestrator-replay-close-btn')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(find.byType(OrchestratorMemberStreamView), findsNothing);

      // 10) Exiting orchestrator mode via mode dropdown clears all orchestrator
      // state and informs the kernel on the next normal turn.
      await _openModeMenu(tester);
      await tester.tap(find.text('Agent'));
      await tester.pumpAndSettle();
      expect(env.session.activeOrchestratorMode, isNull);
      expect(env.session.isOrchestratorSwarmActive, isFalse);
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(find.byKey(const ValueKey('orchestrator-mention-strip')), findsNothing);
      expect(find.textContaining('插话给'), findsNothing);
      expect(find.textContaining('直接发消息给指挥官'), findsNothing);

      await _setComposerText(tester, '总结一下吧');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(env.kernel.sentTurns, hasLength(1));
      expect(
        env.kernel.sentTurns.single.notes.join('\n'),
        contains('exited BaoCode Orchestrator Mode'),
      );
    },
  );

  testWidgets(
    'live host design routes prompts to real AI on infinite canvas without canned greetings and opens FloatDOM node editor cleanly',
    (tester) async {
      final liveHost = _LiveHostDelegate();
      final env = await _pumpOrchestratorChat(tester, customHost: liveHost);

      // Start design via "新建编排模式…".
      await _openModeMenu(tester);
      await tester.tap(find.text('新建编排模式…'));
      await tester.pumpAndSettle();

      // Zero fake greeting bubble; infinite canvas shows live discovered agents.
      expect(find.byType(OrchestratorDesignGreetingCard), findsNothing);
      expect(find.byType(OrchestratorInfiniteCanvas), findsOneWidget);
      expect(find.textContaining('Live ACP'), findsOneWidget);

      // User types directly into the composer -> routes through ChatSession.send
      // to the live kernel with activeModeSystemNote(), WITHOUT local heuristics.
      const prompt = '结合当前仓库，用我本机的 Live ACP 和 Claude 搭一个开发加审查模式';
      await _setComposerText(tester, prompt);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(env.kernel.sentTurns, hasLength(1));
      expect(env.kernel.sentTurns.single.text, prompt);
      expect(
        env.kernel.sentTurns.single.notes.join('\n'),
        contains('BaoCode Orchestrator Mode Designer is active'),
      );
      expect(env.session.orchestrator.draft, isNull);

      // AI agent publishes a live blueprint draft via applyDraft (as
      // mcp__baocode__orchestrator_draft does).
      env.session.orchestrator.applyDraft(
        const OrchestratorMode(
          id: 'ai-draft-1',
          name: 'AI 定制队',
          description: 'Live ACP 开发',
          roles: [
            OrchestratorRole(
              id: 'r1',
              stage: OrchestratorRoleStage.build,
              name: '开发',
              duty: '实现功能',
              agentId: 'custom-acp',
              agentLabel: 'Live ACP',
              model: 'live-acp-v1',
            ),
          ],
        ),
        commentary: '已按本机 Live ACP 搭好方案：',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('canvas-node-r1')), findsOneWidget);

      // Clicking the published node opens its FloatDOM editor cleanly.
      await tester.tap(find.byKey(const ValueKey('canvas-node-r1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('float-editor-r1')), findsOneWidget);
      expect(env.kernel.sentTurns, hasLength(1));
    },
  );

  test(
    'interleaves orchestrator cards chronologically with transcript turns and hides internal plumbing',
    () async {
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      late _FakeModeKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-interleave',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: 'Fake kernel',
        create: (_) => kernel = _FakeModeKernel(descriptor),
      );
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        historyCount: 0,
        orchestratorStore: store,
      );
      addTearDown(session.dispose);

      session.selectOrchestratorMode(store.modes.first);

      // Turn 1: User request + successful orchestrator MCP tool call (should be
      // hidden) + failed orchestrator MCP tool call (should stay visible).
      session.send(const ComposerMessage(text: 'Turn 1 user prompt'));
      await Future<void>.delayed(Duration.zero);
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'tool-ok',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'spawn',
            tool: 'mcp__baocode__orchestrator_spawn',
            status: ToolStatus.succeeded,
          ),
        ),
      );
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'tool-fail',
          const ToolCallItem(
            kind: ToolKind.other,
            target: 'spawn-conflict',
            tool: 'mcp__baocode__orchestrator_spawn',
            status: ToolStatus.failed,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Emit opening contract + peer message after Turn 1.
      session.orchestrator.publishContract(
        OrchestratorContract(
          id: 'c-1',
          modeName: '自定义编排器',
          title: '分工契约',
          coordinatorLabel: 'Opus',
          createdAt: DateTime.now(),
          entries: const [
            OrchestratorContractEntry(
              memberId: 'be',
              roleName: '后端开发',
              scopeSummary: '短信接口',
              filesOwned: ['lib/sms.dart'],
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );
      session.orchestrator.postMessage(
        from: '后端开发',
        to: '审查',
        kind: OrchestratorBoardPostKind.handoff,
        body: '接口写完了',
      );

      // Internal coordinator wake bubble injected into _transcript must be hidden.
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'internal-wake',
          const UserMessageItem(
            text: '[handoff] 接口写完了',
            fromAgent: '后端开发',
            fromSession: orchestratorInternalSessionTag,
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Turn 2: User follow-up arrives AFTER Turn 1's orchestrator cards.
      session.send(const ComposerMessage(text: 'Turn 2 user follow-up'));
      await Future<void>.delayed(Duration.zero);

      // Delivery arrives AFTER Turn 2.
      session.orchestrator.completeRun(
        headline: '已完成交付',
        highlights: const ['测试全绿'],
      );

      final items = [for (var i = 0; i < session.itemCount; i++) session.itemAt(i)];

      // Internal successful MCP call and internal coordinator wake are hidden.
      expect(
        items.whereType<ToolCallItem>().map((t) => t.target),
        equals(['spawn-conflict']),
      );
      expect(
        items.whereType<UserMessageItem>().where(
          (u) => u.fromSession == orchestratorInternalSessionTag,
        ),
        isEmpty,
      );

      // Strict chronological order:
      // Turn 1 user -> failed tool -> Contract -> PeerMsg -> Turn 2 user -> Delivery.
      final idxTurn1 = items.indexWhere(
        (i) => i is UserMessageItem && i.text == 'Turn 1 user prompt',
      );
      final idxContract = items.indexWhere(
        (i) =>
            i is OrchestratorTimelineChatItem &&
            i.entry is OrchestratorContractItem,
      );
      final idxPeer = items.indexWhere(
        (i) =>
            i is OrchestratorTimelineChatItem &&
            i.entry is OrchestratorPeerMessageItem,
      );
      final idxTurn2 = items.indexWhere(
        (i) => i is UserMessageItem && i.text == 'Turn 2 user follow-up',
      );
      final idxDelivery = items.indexWhere(
        (i) =>
            i is OrchestratorTimelineChatItem &&
            i.entry is OrchestratorDeliveryItem,
      );

      expect(idxTurn1, greaterThanOrEqualTo(0));
      expect(idxContract, greaterThan(idxTurn1));
      expect(idxPeer, greaterThan(idxContract));
      expect(idxTurn2, greaterThan(idxPeer));
      expect(idxDelivery, greaterThan(idxTurn2));
    },
  );

  test(
    'orchestrator design and war-room cards persist across mode switches, clearMode, and session reopen',
    () async {
      final modeStore = OrchestratorStore(
        storage: MemoryOrchestratorModeStorage(),
      );
      final sessionStore = OrchestratorSessionStore(
        storage: MemoryOrchestratorSessionStorage(),
      );

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-persist',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: 'Fake kernel',
        create: (_) => _FakeModeKernel(descriptor),
      );

      // Session 1: design blueprint -> save -> start -> war-room contract + peer -> clearMode -> re-enter design.
      final session1 = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/persist'),
        historyCount: 0,
        orchestratorStore: modeStore,
        orchestratorSessionStore: sessionStore,
      );

      session1.startOrchestratorDesign(
        existingModeId: OrchestratorStore.customDefaultId,
      );
      await session1.saveOrchestratorDraft();
      session1.startWithSavedOrchestratorMode();

      session1.send(const ComposerMessage(text: 'Run task 1'));
      await Future<void>.delayed(Duration.zero);

      session1.orchestrator.publishContract(
        OrchestratorContract(
          id: 'c-persist-1',
          modeName: '自定义编排器',
          title: '分工契约',
          coordinatorLabel: 'Opus',
          createdAt: DateTime(2026, 12, 24, 16, 10),
          entries: const [],
        ),
      );
      session1.orchestrator.postMessage(
        from: '开发',
        to: '审查',
        kind: OrchestratorBoardPostKind.handoff,
        body: '完成开发',
      );

      // Switching back to plain Agent/Ask (clearMode) keeps panel & stream cards intact.
      session1.selectOrchestratorMode(null);
      expect(session1.orchestrator.hasPanelContent, isTrue);
      var entries = [
        for (var i = 0; i < session1.itemCount; i++)
          if (session1.itemAt(i) case OrchestratorTimelineChatItem(:final entry))
            entry,
      ];
      expect(entries.whereType<OrchestratorContractItem>(), hasLength(1));
      expect(entries.whereType<OrchestratorPeerMessageItem>(), hasLength(1));

      // Entering design mode again keeps all war-room cards visible too.
      session1.startOrchestratorDesign(
        existingModeId: OrchestratorStore.codeAndTestId,
      );
      entries = [
        for (var i = 0; i < session1.itemCount; i++)
          if (session1.itemAt(i) case OrchestratorTimelineChatItem(:final entry))
            entry,
      ];
      expect(
        session1.orchestrator.timeline.whereType<OrchestratorBlueprintItem>(),
        hasLength(2),
      );
      expect(entries.whereType<OrchestratorContractItem>(), hasLength(1));
      expect(entries.whereType<OrchestratorPeerMessageItem>(), hasLength(1));

      // Dispose flushes the snapshot to OrchestratorSessionStore.
      session1.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Session 2 reopens the same sessionId and restores EVERY card & panel state!
      final session2 = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: '/workspace/persist',
          resume: SessionRecord(
            id: 'fake-orch-session',
            title: 'Persisted',
            cwd: '/workspace/persist',
            updatedAt: DateTime(2026, 12, 24, 16, 12),
          ),
        ),
        historyCount: 0,
        orchestratorStore: modeStore,
        orchestratorSessionStore: sessionStore,
      );
      addTearDown(session2.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(session2.orchestrator.hasPanelContent, isTrue);
      expect(
        session2.orchestrator.timeline.whereType<OrchestratorBlueprintItem>(),
        hasLength(2),
      );
      final restoredEntries = [
        for (var i = 0; i < session2.itemCount; i++)
          if (session2.itemAt(i) case OrchestratorTimelineChatItem(:final entry))
            entry,
      ];
      expect(restoredEntries.whereType<OrchestratorContractItem>(), hasLength(1));
      expect(restoredEntries.whereType<OrchestratorPeerMessageItem>(), hasLength(1));
    },
  );

  test(
    'restored stale oversized orchestrator anchors never drift below later user turns',
    () async {
      final modeStore = OrchestratorStore(
        storage: MemoryOrchestratorModeStorage(),
      );
      final sessionStore = OrchestratorSessionStore(
        storage: MemoryOrchestratorSessionStorage(),
      );

      // Seed a pre-restart snapshot whose saved integer anchors (99) exceed the
      // resumed transcript length, with 18:20 timestamps (exact Image #9 bug).
      await sessionStore.save('fake-orch-session', {
        'version': 1,
        'entryAnchors': {'p-1820': 99, 'del-1820': 99},
        'runtime': {
          'phase': 'completed',
          'seqCounter': 1,
          'itemCounter': 2,
          'timeline': [
            {
              'type': 'peer_message',
              'id': 'p-1820',
              'timestamp': '2026-12-24T18:20:00.000',
              'post': {
                'seq': 1,
                'from': '指挥官',
                'fromAgent': 'claude-code',
                'fromModel': 'inherit',
                'to': 'all',
                'kind': 'done',
                'body': '只读对抗审查结束',
                'timestamp': '2026-12-24T18:20:00.000',
              },
            },
            {
              'type': 'delivery',
              'id': 'del-1820',
              'timestamp': '2026-12-24T18:20:05.000',
              'summary': {
                'id': 'd-1',
                'headline': '只读对抗审查结论',
                'highlights': ['P0-1 问题'],
                'timestamp': '2026-12-24T18:20:05.000',
              },
            },
          ],
        },
      });

      late _FakeModeKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-order',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: '',
        create: (_) => kernel = _FakeModeKernel(descriptor),
      );

      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: '/workspace/order',
          resume: SessionRecord(
            id: 'fake-orch-session',
            title: 'Order test',
            cwd: '/workspace/order',
            updatedAt: DateTime(2026, 12, 24, 18, 20),
          ),
        ),
        historyCount: 0,
        orchestratorStore: modeStore,
        orchestratorSessionStore: sessionStore,
      );
      addTearDown(session.dispose);

      // Resumed history has Turn 1 (18:10 -> 18:20).
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'u1',
          UserMessageItem(
            text: '评审最近代码改动并给结论',
            sentAt: DateTime(2026, 12, 24, 18, 10),
          ),
        ),
      );
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'a1',
          AssistantTextItem(
            '第一轮评审结果',
            at: DateTime(2026, 12, 24, 18, 20),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Later at 19:12, user sends a brand-new turn "总结一下吧" + assistant reply.
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'u2',
          UserMessageItem(
            text: '总结一下吧',
            sentAt: DateTime(2026, 12, 24, 19, 12),
          ),
        ),
      );
      kernel._events.add(
        ItemUpserted(
          ++kernel._seq,
          'a2',
          AssistantTextItem(
            '一句话总结',
            at: DateTime(2026, 12, 24, 19, 12, 18),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final items = [for (var i = 0; i < session.itemCount; i++) session.itemAt(i)];
      final idxA1 = items.indexWhere(
        (i) => i is AssistantTextItem && i.text == '第一轮评审结果',
      );
      final idxPeer = items.indexWhere(
        (i) =>
            i is OrchestratorTimelineChatItem &&
            i.entry is OrchestratorPeerMessageItem,
      );
      final idxDelivery = items.indexWhere(
        (i) =>
            i is OrchestratorTimelineChatItem &&
            i.entry is OrchestratorDeliveryItem,
      );
      final idxU2 = items.indexWhere(
        (i) => i is UserMessageItem && i.text == '总结一下吧',
      );
      final idxA2 = items.indexWhere(
        (i) => i is AssistantTextItem && i.text == '一句话总结',
      );

      // Strict natural chronological order:
      // Turn 1 reply (18:20) -> 18:20 peer -> 18:20 delivery -> Turn 2 user (19:12) -> Turn 2 reply (19:12)!
      expect(idxA1, greaterThanOrEqualTo(0));
      expect(idxPeer, greaterThan(idxA1));
      expect(idxDelivery, greaterThan(idxPeer));
      expect(idxU2, greaterThan(idxDelivery));
      expect(idxA2, greaterThan(idxU2));
    },
  );

  testWidgets(
    'canvas nodes use next-button glass-pill style showing kernel icon, model & effort and allow editing both role and leader in standby',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late _FakeModelEffortKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'antigravity',
        label: 'Antigravity',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => kernel = _FakeModelEffortKernel(descriptor),
      );

      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/baocode'),
        historyCount: 0,
        orchestratorStore: store,
        orchestratorSessionStore: OrchestratorSessionStore(
          storage: MemoryOrchestratorSessionStorage(),
        ),
        orchestratorHost: const NoopOrchestratorHostDelegate(),
      );
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: session, embedded: true),
        ),
      );
      await tester.pumpAndSettle();

      // Activate built-in standby mode ("自定义编排器"): opens directly with
      // the topology canvas always visible.
      await _openModeMenu(tester);
      await tester.tap(find.text('自定义编排器'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );

      // 1) Nodes render with next-button OpticalControlSurface glass-pill (radius 13)
      // and prioritize live kernel icon + model + thinking strength!
      final leaderNode = find.byKey(const ValueKey('canvas-node-leader'));
      final roleNode = find.byKey(const ValueKey('canvas-node-r1'));
      expect(leaderNode, findsOneWidget);
      expect(roleNode, findsOneWidget);

      final pillSurface = tester.widget<OpticalControlSurface>(
        find
            .descendant(
              of: roleNode,
              matching: find.byType(OpticalControlSurface),
            )
            .first,
      );
      expect(pillSurface.borderRadius, BorderRadius.circular(13));
      expect(
        find.descendant(of: leaderNode, matching: find.text('Gemini Neon')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: leaderNode, matching: find.text('· XHigh')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: roleNode, matching: find.text('gpt-5.4-codex')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: roleNode, matching: find.text('· High')),
        findsOneWidget,
      );

      // 2) Clicking a role pill in Standby edits kernel, model & effort directly
      // via the unified ComposerPicker (left kernel rail + model list + hover
      // effort submenu) without bouncing into Design mode!
      await tester.tap(roleNode);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('float-editor-r1')), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);

      // Open unified model & effort picker: left kernel rail + right models.
      await tester.tap(find.byKey(const ValueKey('float-role-model-r1')));
      await tester.pumpAndSettle();
      expect(find.text('Claude Code'), findsWidgets);
      expect(find.text('Codex'), findsWidgets);
      expect(find.text('gpt-5.4-mini'), findsWidgets);

      // Hover gpt-5.4-mini to reveal its thinking-strength submenu, pick Low.
      await mouse.moveTo(tester.getCenter(find.text('gpt-5.4-mini').last));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Low').last);
      await tester.pumpAndSettle();

      expect(session.isDesigningOrchestrator, isFalse);
      expect(session.activeOrchestratorMode?.roles.first.model, 'gpt-5.4-mini');
      expect(session.activeOrchestratorMode?.roles.first.effort, 'low');
      expect(
        store.byId(OrchestratorStore.customDefaultId)?.roles.first.model,
        'gpt-5.4-mini',
      );
      expect(
        store.byId(OrchestratorStore.customDefaultId)?.roles.first.effort,
        'low',
      );
      expect(
        find.descendant(of: roleNode, matching: find.text('gpt-5.4-mini')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: roleNode, matching: find.text('· Low')),
        findsOneWidget,
      );

      // Also verify switching kernel via the left rail + picking model & effort.
      await tester.tap(find.byKey(const ValueKey('float-role-model-r1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Claude Code').last);
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('claude-opus-4-6').last));
      await tester.pumpAndSettle();
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();

      expect(
        session.activeOrchestratorMode?.roles.first.agentId,
        'claude-code',
      );
      expect(
        session.activeOrchestratorMode?.roles.first.model,
        'claude-opus-4-6',
      );
      expect(session.activeOrchestratorMode?.roles.first.effort, 'high');

      // 3) Clicking the Leader ("指挥官") pill in Standby opens FloatDOM and lets
      // the user directly switch the live coordinator's model & thinking strength
      // through the same unified ComposerPicker!
      await tester.tap(leaderNode);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('float-editor-leader')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('float-leader-model')));
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('Claude Opus 4.6').last));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Medium').last);
      await tester.pumpAndSettle();

      expect(kernel.model.selected, 'claude-opus-4-6');
      expect(kernel.effort.selected, 'medium');
      expect(
        find.descendant(of: leaderNode, matching: find.text('Claude Opus 4.6')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: leaderNode, matching: find.text('· Medium')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'non-empty business chat opens isolated Design Studio with zero pollution and supports multi-run archive replay',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester);
      final mode = env.store.byId(OrchestratorStore.customDefaultId)!;

      // Existing business turn in the main conversation.
      await _setComposerText(tester, '先排查线上接口超时');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final baselineItemCount = env.session.itemCount;
      expect(baselineItemCount, greaterThan(0));

      // Open Design Studio from a NON-EMPTY conversation via mode picker.
      await _openModeMenu(tester);
      await tester.tap(find.text('新建编排模式…'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );

      // Iterate inside Design Studio -> zero pollution in business chat.
      await _setComposerText(tester, '写 Flutter 和后端，最后 Gemini 审查');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(env.session.itemCount, baselineItemCount);
      expect(find.byKey(const ValueKey('canvas-save-btn')), findsOneWidget);

      // Cancel returns directly to untouched business conversation.
      await tester.tap(find.byKey(const ValueKey('canvas-cancel-design-btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(env.session.itemCount, baselineItemCount);

      // Run 1: select mode -> send task -> spawn -> complete (auto-retires dock).
      env.session.selectOrchestratorMode(mode);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );

      await _setComposerText(tester, '第一轮：修登录接口');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      await env.session.orchestrator.spawnMember(
        id: 'm1',
        name: '一轮后端',
        role: '后端',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: '修登录',
      );
      await env.session.orchestrator.controlMember(
        memberId: 'm1',
        action: OrchestratorControlAction.kill,
        force: true,
      );
      final delivery1 = env.session.orchestrator.completeRun(
        headline: '第一轮登录修复交付',
        highlights: const ['一轮完成'],
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);

      // Run 2 starts fresh without stale Run 1 member nodes on live canvas.
      await _setComposerText(tester, '第二轮：补限流单测');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('canvas-member-node-m1')), findsNothing);
      await env.session.orchestrator.spawnMember(
        id: 'm2',
        name: '二轮测试',
        role: '测试',
        agentId: 'antigravity',
        model: 'gemini-4-neon-high',
        brief: '补单测',
      );
      await env.session.orchestrator.controlMember(
        memberId: 'm2',
        action: OrchestratorControlAction.kill,
        force: true,
      );
      final delivery2 = env.session.orchestrator.completeRun(
        headline: '第二轮单测交付',
        highlights: const ['二轮完成'],
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);

      // Both archived runs survive snapshot serialization/deserialization.
      final snap = env.session.orchestrator.toSnapshotJson();
      final restored = OrchestratorRuntime(store: env.store);
      addTearDown(restored.dispose);
      expect(restored.restoreSnapshotJson(snap), isTrue);
      expect(restored.archivedRunById(delivery1.id)?.headline, '第一轮登录修复交付');
      expect(restored.archivedRunById(delivery2.id)?.headline, '第二轮单测交付');

      // Expand Run 1's delivery row, then reopen its historical topology!
      final deliveryHeader1 = find.byKey(
        ValueKey('delivery-header-${delivery1.id}'),
      );
      await tester.ensureVisible(deliveryHeader1);
      await tester.tap(deliveryHeader1);
      await tester.pumpAndSettle();

      final replayBtn1 = find.byKey(
        ValueKey('delivery-inspect-topology-${delivery1.id}'),
      );
      await tester.ensureVisible(replayBtn1);
      await tester.tap(replayBtn1);
      await tester.pumpAndSettle();
      expect(find.textContaining('历史回看'), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-member-node-m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('canvas-member-node-m2')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('orchestrator-replay-close-btn')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
    },
  );

  testWidgets(
    'restart restore finalizes working members on completeRun, prevents stale standby mix, preserves legacy archive replay & avoids ID collisions',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final modeStore = OrchestratorStore(
        storage: MemoryOrchestratorModeStorage(),
      );
      addTearDown(modeStore.dispose);
      final sessionStore = OrchestratorSessionStore(
        storage: MemoryOrchestratorSessionStorage(),
      );

      // Seed a pre-fix legacy snapshot (no `archivedRuns` key, `itemCounter: 1`,
      // delivery id `delivery-7`, and an earlier `working` member with empty brief).
      await sessionStore.save('fake-orch-session', {
        'version': 1,
        'runtime': {
          'phase': 'completed',
          'seqCounter': 1,
          'itemCounter': 1,
          'members': [
            {
              'id': 'legacy-m1',
              'name': '挑刺单测',
              'role': '审查',
              'agentId': 'antigravity',
              'agentLabel': 'Antigravity',
              'model': 'gemini-4-neon-high',
              'status': 'working',
              'stage': 'verify',
              'brief': '',
              'filesOwned': [],
            },
          ],
          'delivery': {
            'id': 'delivery-7',
            'headline': '重启前旧交付结论',
            'highlights': ['旧交付摘要'],
            'timestamp': '2026-12-24T18:20:00.000',
          },
          'timeline': [
            {
              'type': 'delivery',
              'id': 'delivery-7',
              'timestamp': '2026-12-24T18:20:00.000',
              'summary': {
                'id': 'delivery-7',
                'headline': '重启前旧交付结论',
                'highlights': ['旧交付摘要'],
                'timestamp': '2026-12-24T18:20:00.000',
              },
            },
          ],
        },
      });

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-restore',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: '',
        create: (_) => _FakeModeKernel(descriptor),
      );

      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: KernelContext(
          cwd: '/workspace/restore',
          resume: SessionRecord(
            id: 'fake-orch-session',
            title: 'Restored',
            cwd: '/workspace/restore',
            updatedAt: DateTime(2026, 12, 24, 18, 20),
          ),
        ),
        historyCount: 0,
        orchestratorStore: modeStore,
        orchestratorSessionStore: sessionStore,
      );
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(session: session, embedded: true),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Completed restored session starts clean with zero top dock chrome.
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-collapsed')),
        findsNothing,
      );

      // 2) Legacy delivery card automatically synthesized an archive with
      // normalized `done` member status and opens cleanly in `历史回看`.
      final legacyHeader = find.byKey(
        const ValueKey('delivery-header-delivery-7'),
      );
      await tester.tap(legacyHeader);
      await tester.pumpAndSettle();
      final replayBtn = find.byKey(
        const ValueKey('delivery-inspect-topology-delivery-7'),
      );
      expect(replayBtn, findsOneWidget);
      await tester.tap(replayBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('历史回看'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('canvas-member-node-legacy-m1')),
        findsOneWidget,
      );
      expect(
        session.orchestrator
            .archivedRunById('delivery-7')!
            .members
            .single
            .status,
        OrchestratorMemberStatus.done,
      );

      // Clicking archived member with empty brief/board shows graceful fallback.
      await tester.tap(
        find.byKey(const ValueKey('canvas-member-node-legacy-m1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无该成员的独立对话记录'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('orchestrator-replay-close-btn')),
      );
      await tester.pumpAndSettle();

      // 3) Selecting a different mode in Standby never mixes stale `legacy-m1`
      // into the new Standby blueprint!
      final standbyMode = modeStore.byId(OrchestratorStore.codeAndTestId)!;
      session.selectOrchestratorMode(standbyMode);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('canvas-member-node-legacy-m1')),
        findsNothing,
      );

      // 4) Running a new round and calling `completeRun` directly (WITHOUT
      // manually killing the working member) auto-finalizes members to `done`,
      // auto-retires the top dock, and allocates a non-colliding ID > 7!
      session.send(const ComposerMessage(text: '重启后新一轮任务'));
      await tester.pumpAndSettle();
      await session.orchestrator.spawnMember(
        id: 'fresh-1',
        name: '新轮开发',
        role: '开发',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: '新任务',
      );
      final nextDelivery = session.orchestrator.completeRun(
        headline: '新轮交付',
        highlights: const ['通过'],
      );
      await tester.pumpAndSettle();
      expect(nextDelivery.id, isNot('delivery-7'));
      expect(
        session.orchestrator.archivedRunById('delivery-7')?.headline,
        '重启前旧交付结论',
      );
      expect(
        session.orchestrator.archivedRunById(nextDelivery.id)?.headline,
        '新轮交付',
      );
      expect(find.byType(OrchestratorInfiniteCanvas), findsNothing);
      expect(session.isOrchestratorSwarmActive, isFalse);
    },
  );

  testWidgets(
    'floating side-panel rail moves below OrchestratorTopDock into the message area and hides during Design Studio',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-rail',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: '',
        create: (_) => _FakeModeKernel(descriptor),
      );
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/rail'),
        historyCount: 0,
        orchestratorStore: store,
        orchestratorSessionStore: OrchestratorSessionStore(
          storage: MemoryOrchestratorSessionStorage(),
        ),
      );
      addTearDown(session.dispose);

      final panel = AgentSidePanel();
      addTearDown(panel.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AgentSidePanelArea(
            panel: panel,
            railTop: 50,
            rail: const SizedBox(
              key: ValueKey('test-side-rail'),
              width: 32,
              height: 96,
            ),
            builder: (_) => const SizedBox.shrink(),
            child: ChatScreen(session: session, embedded: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final railFinder = find.byKey(const ValueKey('test-side-rail'));
      expect(railFinder, findsOneWidget);
      final baseY = tester.getTopLeft(railFinder).dy;
      expect(baseY, closeTo(50, 1));

      // Selecting a mode keeps the top dock always open, pushing the rail
      // squarely into the message area below the canvas.
      session.selectOrchestratorMode(
        store.byId(OrchestratorStore.customDefaultId)!,
      );
      await tester.pumpAndSettle();
      final expandedCanvasBottom = tester
          .getBottomLeft(
            find.byKey(const ValueKey('orchestrator-dock-resize-handle')),
          )
          .dy;
      expect(
        tester.getTopLeft(railFinder).dy,
        greaterThan(expandedCanvasBottom),
      );

      // Opening Design Studio hides the floating rail completely so it never
      // obscures `保存并启用`.
      session.startOrchestratorDesign();
      await tester.pumpAndSettle();
      expect(railFinder, findsNothing);

      // Cancelling Design Studio + exiting orchestrator restores rail to baseY.
      session.cancelOrchestratorDesign();
      session.selectOrchestratorMode(null);
      await tester.pumpAndSettle();
      expect(railFinder, findsOneWidget);
      expect(tester.getTopLeft(railFinder).dy, closeTo(baseY, 1));
    },
  );

  testWidgets(
    'titled card merges orchestrator controls as text buttons into single header, allows inline mode rename, and spans full-bleed dot grid behind header & composer',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'fake-card-header',
        label: 'Fake',
        icon: Icons.smart_toy,
        description: '',
        create: (_) => _FakeModeKernel(descriptor),
      );
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      addTearDown(store.dispose);
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/card'),
        historyCount: 0,
        orchestratorStore: store,
        orchestratorSessionStore: OrchestratorSessionStore(
          storage: MemoryOrchestratorSessionStorage(),
        ),
      );
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ChatScreen(
            session: session,
            title: '评审最近代码改动并给结论',
            island: const Color(0xFF1E2025),
            cardTrailing: const Row(
              key: ValueKey('card-trailing-icons'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.terminal, size: 16),
                SizedBox(width: 8),
                Icon(Icons.view_sidebar, size: 16),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter Design Mode for an existing mode.
      session.startOrchestratorDesign(
        existingModeId: OrchestratorStore.customDefaultId,
      );
      await tester.pumpAndSettle();

      // 1) Text buttons sit on the EXACT SAME single header row to the left of
      // `cardTrailing` (zero double-stacked second header bar!).
      final cancelBtn = find.byKey(const ValueKey('canvas-cancel-design-btn'));
      final saveBtn = find.byKey(const ValueKey('canvas-save-btn'));
      final trailingIcons = find.byKey(const ValueKey('card-trailing-icons'));
      expect(cancelBtn, findsOneWidget);
      expect(saveBtn, findsOneWidget);
      expect(
        tester.getCenter(saveBtn).dy,
        closeTo(tester.getCenter(trailingIcons).dy, 2),
      );
      expect(
        tester.getTopRight(saveBtn).dx,
        lessThan(tester.getTopLeft(trailingIcons).dx),
      );

      // 2) Design-mode nodes preserve the exact next-button raised
      // ThicknessBorderDecoration glass-pill texture (never flat dashed boxes).
      final designPill = tester.widget<OpticalControlSurface>(
        find
            .descendant(
              of: find.byKey(const ValueKey('canvas-node-leader')),
              matching: find.byType(OpticalControlSurface),
            )
            .first,
      );
      expect(designPill.fallbackDecoration, isA<ThicknessBorderDecoration>());

      // Full-bleed dot-grid spans continuously across the entire Island card
      // (behind the single card header AND behind the bottom composer).
      final backdrop = find.byType(OrchestratorDotGridBackdrop);
      expect(backdrop, findsOneWidget);
      final islandRect = tester.getRect(find.byType(Island));
      final backdropRect = tester.getRect(backdrop);
      expect(backdropRect.top, closeTo(islandRect.top, 2));
      expect(backdropRect.bottom, closeTo(islandRect.bottom, 2));

      // 3) Both Design Mode and Use Mode render a lifted capsule with stacked
      // participating agent icons + mode name (zero `角色` count clutter), and
      // clicking the capsule in Design Mode renames the mode inline!
      final capsule = find.byKey(const ValueKey('orchestrator-header-capsule'));
      final iconStack = find.byKey(
        const ValueKey('orchestrator-agent-icon-stack'),
      );
      final nameDisplay = find.byKey(
        const ValueKey('orchestrator-mode-name-display'),
      );
      expect(capsule, findsOneWidget);
      expect(iconStack, findsOneWidget);
      expect(nameDisplay, findsOneWidget);
      expect(find.textContaining('角色'), findsNothing);
      expect(
        tester.getCenter(capsule).dy,
        closeTo(tester.getCenter(trailingIcons).dy, 2),
      );
      await tester.tap(capsule);
      await tester.pumpAndSettle();
      final nameInput = find.byKey(
        const ValueKey('orchestrator-mode-name-input'),
      );
      expect(nameInput, findsOneWidget);
      await tester.enterText(nameInput, '蓝鲸全栈精锐队');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(session.orchestrator.draft?.mode.name, '蓝鲸全栈精锐队');
      expect(find.text('蓝鲸全栈精锐队'), findsOneWidget);

      // Save & enable -> stays open directly with full-bleed dot-grid, and the
      // lightweight bare-icon mode label sits cleanly in FRONT of the native
      // conversation title!
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();
      expect(session.isDesigningOrchestrator, isFalse);
      expect(session.activeOrchestratorMode?.name, '蓝鲸全栈精锐队');
      expect(find.byType(OrchestratorDotGridBackdrop), findsOneWidget);
      final expandedBackdrop = tester.getRect(
        find.byType(OrchestratorDotGridBackdrop),
      );
      expect(expandedBackdrop.top, closeTo(islandRect.top, 2));
      expect(expandedBackdrop.bottom, closeTo(islandRect.bottom, 2));
      expect(capsule, findsOneWidget);
      expect(iconStack, findsOneWidget);
      expect(find.textContaining('角色'), findsNothing);
      final convTitle = find.text('评审最近代码改动并给结论');
      expect(convTitle, findsOneWidget);
      expect(
        tester.getTopRight(capsule).dx,
        lessThan(tester.getTopLeft(convTitle).dx),
      );
      expect(
        find.byKey(const ValueKey('orchestrator-dock-toggle-btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-dock-edit-btn')),
        findsNothing,
      );
      final exitBtn = find.byKey(
        const ValueKey('canvas-exit-orchestrator-btn'),
      );
      expect(
        tester.getCenter(exitBtn).dy,
        closeTo(tester.getCenter(trailingIcons).dy, 2),
      );
    },
  );

  test(
    'pickSmartOrchestratorPorts avoids tangled edges across all 4 cardinal relative positions',
    () {
      const origin = Rect.fromLTWH(100, 100, 240, 54);

      // Classic L -> R horizontal layout
      const rightTarget = Rect.fromLTWH(420, 100, 240, 54);
      expect(
        pickSmartOrchestratorPorts(origin, rightTarget),
        (
          fromSide: OrchestratorPortSide.right,
          toSide: OrchestratorPortSide.left,
        ),
      );

      // Dragged below origin (Image #18): exits bottom -> enters top!
      const belowTarget = Rect.fromLTWH(180, 220, 240, 54);
      expect(
        pickSmartOrchestratorPorts(origin, belowTarget),
        (
          fromSide: OrchestratorPortSide.bottom,
          toSide: OrchestratorPortSide.top,
        ),
      );

      // Dragged above origin: exits top -> enters bottom!
      const aboveTarget = Rect.fromLTWH(140, 10, 240, 54);
      expect(
        pickSmartOrchestratorPorts(origin, aboveTarget),
        (
          fromSide: OrchestratorPortSide.top,
          toSide: OrchestratorPortSide.bottom,
        ),
      );

      // Dragged to the left of origin: exits left -> enters right!
      const leftTarget = Rect.fromLTWH(-200, 100, 240, 54);
      expect(
        pickSmartOrchestratorPorts(origin, leftTarget),
        (
          fromSide: OrchestratorPortSide.left,
          toSide: OrchestratorPortSide.right,
        ),
      );

      // Review-reject returning left on same row arcs cleanly overhead (`top -> top`).
      expect(
        pickSmartOrchestratorPorts(
          rightTarget,
          origin,
          preferOverheadArch: true,
        ),
        (
          fromSide: OrchestratorPortSide.top,
          toSide: OrchestratorPortSide.top,
        ),
      );
    },
  );

  testWidgets(
    'saved orchestrator modes (including defaults) can be deleted from mode dropdown and design header with confirmation',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester, locale: const Locale('zh'));
      expect(env.store.modes.length, 2);

      // Select the first mode so deleting it also clears active mode cleanly.
      await _openModeMenu(tester);
      await tester.tap(find.text('自定义编排器'));
      await tester.pumpAndSettle();
      expect(
        env.session.activeOrchestratorMode?.id,
        OrchestratorStore.customDefaultId,
      );

      // Hover in dropdown -> tap "删除" -> cancel keeps mode intact.
      await _openModeMenu(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('自定义编排器').last));
      await tester.pump();
      expect(find.text('删除'), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();

      expect(find.text('删除编排模式「自定义编排器」？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(env.store.byId(OrchestratorStore.customDefaultId), isNotNull);

      // Confirm delete removes the mode and clears active orchestrator mode.
      await _openModeMenu(tester);
      await mouse.moveTo(tester.getCenter(find.text('自定义编排器').last));
      await tester.pump();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();

      expect(env.store.byId(OrchestratorStore.customDefaultId), isNull);
      expect(env.store.modes.length, 1);
      expect(env.session.activeOrchestratorMode, isNull);

      // Open Design Studio on the remaining mode ("写测分离") and delete via header button.
      env.session.startOrchestratorDesign(
        existingModeId: OrchestratorStore.codeAndTestId,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('canvas-delete-mode-btn')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('canvas-delete-mode-btn')));
      await tester.pumpAndSettle();
      expect(find.text('删除编排模式「写测分离」？'), findsOneWidget);
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();

      expect(env.store.modes, isEmpty);
      expect(env.session.isDesigningOrchestrator, isFalse);
    },
  );

  testWidgets(
    'idle coordinator with running orchestrator members exposes stop button (both empty and while composing) with confirmation',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester, locale: const Locale('zh'));
      final mode = env.store.byId(OrchestratorStore.customDefaultId)!;
      env.session.selectOrchestratorMode(mode);
      await tester.pumpAndSettle();

      // Spawn two working members while the main coordinator turn is NOT streaming.
      final runtime = env.session.orchestrator;
      await runtime.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '出招',
        agentId: 'claude-code',
        model: 'deepseek',
        brief: '正面评估',
        isolateBranch: false,
      );
      await runtime.spawnMember(
        id: 'right',
        name: '右搏·拆招',
        role: '拆招',
        agentId: 'claude-code',
        model: 'deepseek',
        brief: '反面反驳',
        isolateBranch: false,
      );
      await tester.pumpAndSettle();

      expect(env.session.isStreaming, isFalse);
      expect(env.session.hasRunningOrchestratorMembers, isTrue);
      // Empty composer shows the stop button right where Send normally sits.
      expect(find.byKey(const ValueKey('stop')), findsOneWidget);
      expect(find.byKey(const ValueKey('send')), findsNothing);

      // Typing a message keeps BOTH the Send button and a companion Stop button.
      await _setComposerText(tester, '准备发新消息');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send')), findsOneWidget);
      expect(find.byKey(const ValueKey('stop')), findsOneWidget);

      // Tapping stop asks for confirmation; cancelling keeps members running.
      await tester.tap(find.byKey(const ValueKey('stop')));
      await tester.pumpAndSettle();
      expect(find.text('要停止全部编排器吗？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(env.session.hasRunningOrchestratorMembers, isTrue);
      expect(
        runtime.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.working,
      );

      // Confirming "全部停止" stops all running members and clears stop button.
      await _setComposerText(tester, '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('stop')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('stop')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部停止'));
      await tester.pumpAndSettle();

      expect(env.session.hasRunningOrchestratorMembers, isFalse);
      expect(runtime.phase, OrchestratorPhase.idle);
      expect(
        runtime.memberByIdOrName('left')!.status,
        OrchestratorMemberStatus.waiting,
      );
      expect(
        runtime.memberByIdOrName('right')!.status,
        OrchestratorMemberStatus.waiting,
      );
      expect(find.byKey(const ValueKey('stop')), findsNothing);
      expect(find.byKey(const ValueKey('send')), findsOneWidget);
    },
  );

  testWidgets(
    'switching orchestrator mode while in Design Studio (with isolated design session) auto-saves existing draft and switches canvas immediately',
    (tester) async {
      late KernelDescriptor designDescriptor;
      designDescriptor = KernelDescriptor(
        id: 'fake-design',
        label: 'Design Fake',
        icon: Icons.smart_toy,
        description: 'Fake design kernel',
        create: (_) => _FakeModeKernel(designDescriptor),
      );

      final host = _DesignSessionHostDelegate(designDescriptor);
      final env = await _pumpOrchestratorChat(
        tester,
        locale: const Locale('zh'),
        customHost: host,
      );
      expect(env.store.modes.length, 2);

      // 1) Open "新建编排模式…" -> isolated designSession is created.
      await _openModeMenu(tester);
      await tester.tap(find.text('新建编排模式…'));
      await tester.pumpAndSettle();

      expect(env.session.isDesigningOrchestrator, isTrue);
      expect(env.session.orchestratorDesignSession, isNotNull);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsOneWidget,
      );
      // Empty design canvas hides zoom controls (no nodes yet).
      expect(
        find.byKey(const ValueKey('canvas-zoom-controls')),
        findsNothing,
      );
      // Bottom-left mode pill inside Design Studio reflects the MAIN session
      // ("设计编排模式"), not the isolated designSession's kernel mode.
      final designComposer = find.byKey(
        const ValueKey('orchestrator-design-composer'),
      );
      final designModePicker = find
          .descendant(
            of: designComposer,
            matching: find.byType(ComposerPicker),
          )
          .first;
      expect(
        find.descendant(of: designModePicker, matching: find.text('设计编排模式')),
        findsOneWidget,
      );

      // Switching away from an EMPTY new design directly displays the target
      // mode without saving an empty shell.
      await tester.tap(designModePicker);
      await tester.pumpAndSettle();
      await tester.tap(find.text('写测分离'));
      await tester.pumpAndSettle();

      expect(env.session.isDesigningOrchestrator, isFalse);
      expect(env.session.orchestratorDesignSession, isNull);
      expect(
        env.session.activeOrchestratorMode?.id,
        OrchestratorStore.codeAndTestId,
      );
      expect(env.store.modes.length, 2);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
      expect(host.disposedCount, 1);

      // 2) Open "新建编排模式…" again, generate a draft, then switch directly
      // to "自定义编排器" -> the unsaved draft is auto-saved first AND the UI
      // immediately displays "自定义编排器".
      await _openModeMenu(tester);
      await tester.tap(find.text('新建编排模式…'));
      await tester.pumpAndSettle();
      env.session.orchestrator.applyDraft(
        const OrchestratorMode(
          id: 'auto-saved-new-mode',
          name: '自动保存的新编排',
          description: '',
          roles: [
            OrchestratorRole(
              id: 'r1',
              stage: OrchestratorRoleStage.build,
              name: '实现',
              duty: '写代码',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      // Once the draft has nodes, Design Studio canvas also displays zoom percentage + reset button (no slider).
      expect(
        find.byKey(const ValueKey('canvas-zoom-controls')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('canvas-zoom-percent')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('canvas-zoom-reset-btn')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('canvas-zoom-reset-btn')),
          matching: find.text('复位'),
        ),
        findsOneWidget,
      );

      final designModePicker2 = find
          .descendant(
            of: find.byKey(const ValueKey('orchestrator-design-composer')),
            matching: find.byType(ComposerPicker),
          )
          .first;
      await tester.tap(designModePicker2);
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义编排器'));
      await tester.pumpAndSettle();

      expect(env.session.isDesigningOrchestrator, isFalse);
      expect(
        env.session.activeOrchestratorMode?.id,
        OrchestratorStore.customDefaultId,
      );
      expect(env.store.byId('auto-saved-new-mode'), isNotNull);
      expect(env.store.byId('auto-saved-new-mode')?.name, '自动保存的新编排');
      expect(env.store.modes.length, 3);
      expect(
        find.byKey(const ValueKey('orchestrator-design-overlay')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('orchestrator-top-dock-expanded')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'canvas bottom-right shows zoom percentage and icon+label reset button without slider',
    (tester) async {
      final env = await _pumpOrchestratorChat(tester, locale: const Locale('zh'));
      env.session.selectOrchestratorMode(
        env.store.byId(OrchestratorStore.customDefaultId)!,
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('canvas-zoom-controls')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('canvas-zoom-percent')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('canvas-zoom-reset-btn')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('canvas-zoom-reset-btn')),
          matching: find.text('复位'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('canvas-zoom-reset-btn')),
          matching: find.byIcon(Icons.filter_center_focus_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('canvas-zoom-slider')), findsNothing);

      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      final controller = viewer.transformationController!;
      final initialScale = controller.value.getMaxScaleOnAxis();
      final initialTx = controller.value.storage[12];
      final initialTy = controller.value.storage[13];

      expect(
        tester.widget<Text>(find.byKey(const ValueKey('canvas-zoom-percent'))).data,
        '${(initialScale * 100).round()}%',
      );

      // Zoom & pan manually -> percentage updates live.
      controller.value =
          Matrix4.translationValues(initialTx + 240, initialTy - 180, 0) *
          Matrix4.diagonal3Values(1.5, 1.5, 1.5);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('canvas-zoom-percent'))).data,
        '150%',
      );

      // Tap "复位" -> restores fitted scale, percentage, and centered position.
      await tester.tap(find.byKey(const ValueKey('canvas-zoom-reset-btn')));
      await tester.pumpAndSettle();

      expect(
        controller.value.getMaxScaleOnAxis(),
        closeTo(initialScale, 0.01),
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('canvas-zoom-percent'))).data,
        '${(initialScale * 100).round()}%',
      );
      expect(controller.value.storage[12], closeTo(initialTx, 5.0));
      expect(controller.value.storage[13], closeTo(initialTy, 5.0));
    },
  );
}

class _DesignSessionHostDelegate extends NoopOrchestratorHostDelegate
    implements OrchestratorDesignSessionHost {
  _DesignSessionHostDelegate(this.descriptor);

  final KernelDescriptor descriptor;
  int disposedCount = 0;

  @override
  Object? createDesignSession({String? cwd}) => ChatSession(
    kernel: descriptor,
    kernels: [descriptor],
    kernelContext: KernelContext(cwd: cwd),
    historyCount: 0,
  );

  @override
  void disposeDesignSession(Object session) {
    disposedCount++;
    if (session is ChatSession) {
      if (session.isStreaming) session.stop();
      session.dispose();
    }
  }
}
