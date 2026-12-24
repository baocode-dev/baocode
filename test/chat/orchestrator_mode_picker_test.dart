import 'dart:async';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_picker.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/orchestrator/ui/blueprint_card.dart';
import 'package:baocode/orchestrator/ui/design_greeting_card.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
    _events.add(ItemUpserted(++_seq, turn.id, UserMessageItem(text: turn.text)));
    _events.add(TurnEnded(++_seq, turn.id));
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
      expect(find.text('对话改'), findsNWidgets(2));
      expect(find.text('+ 新建编排模式…'), findsOneWidget);
      expect(find.text('AI 对话生成'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      // English localization parity.
      await _pumpOrchestratorChat(tester, locale: const Locale('en'));
      await _openModeMenu(tester);

      expect(find.text('Saved orchestrator modes'), findsOneWidget);
      expect(find.text('Edit'), findsNWidgets(2));
      expect(find.text('+ New orchestrator mode…'), findsOneWidget);
      expect(find.text('AI chat'), findsOneWidget);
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

      // Sending a normal message attaches activeModeSystemNote to KernelTurn.
      await _setComposerText(tester, '给登录页加上手机号登录');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(env.kernel.sentTurns, hasLength(1));
      expect(
        env.kernel.sentTurns.single.notes.join('\n'),
        contains('Active BaoCode Orchestrator Mode: "自定义编排器"'),
      );

      // Switching back to Ask clears the orchestrator mode cleanly.
      await _openModeMenu(tester);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(env.session.activeOrchestratorMode, isNull);
      expect(env.kernel.currentModeId, 'ask');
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

      // Click "+ 新建编排模式…" in the mode dropdown.
      await _openModeMenu(tester);
      await tester.tap(find.text('+ 新建编排模式…'));
      await tester.pumpAndSettle();

      // Zero popup modal dialogs.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(env.session.isDesigningOrchestrator, isTrue);

      // Mode pill displays "设计编排模式" and greeting + quick intents appear in chat.
      final modePill = find.byType(ComposerPicker).first;
      expect(
        find.descendant(of: modePill, matching: find.text('设计编排模式')),
        findsOneWidget,
      );
      expect(find.byType(OrchestratorDesignGreetingCard), findsOneWidget);

      // Click a quick-intent chip to generate the live interactive blueprint card.
      await tester.tap(
        find.text(OrchestratorRuntime.defaultDesignQuickIntents.first),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OrchestratorBlueprintCard), findsOneWidget);
      expect(find.text('前端界面'), findsOneWidget);
      expect(find.text('后端接口'), findsOneWidget);

      // Refine conversationally via the composer: live blueprint updates in place.
      await _setComposerText(tester, '把审查换成 Opus');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.byType(OrchestratorBlueprintCard), findsOneWidget);
      expect(
        env.session.orchestrator.draft?.mode.verifyRoles.first.model,
        contains('opus'),
      );

      // Save draft to store and verify it appears in the mode dropdown immediately.
      await tester.ensureVisible(find.text('保存为模式'));
      await tester.tap(find.text('保存为模式'));
      await tester.pumpAndSettle();
      expect(env.store.modes.length, 3);
      expect(find.text('立即用此模式开工 →'), findsOneWidget);

      // Switch to saved mode immediately.
      await tester.ensureVisible(find.text('立即用此模式开工 →'));
      await tester.tap(find.text('立即用此模式开工 →'));
      await tester.pumpAndSettle();
      expect(env.session.isDesigningOrchestrator, isFalse);
      expect(env.session.activeOrchestratorMode?.name, '全栈稳健队');
      expect(
        find.descendant(of: modePill, matching: find.text('全栈稳健队')),
        findsOneWidget,
      );

      // Re-open mode dropdown and confirm saved count updated to 3 + inline edit works.
      await _openModeMenu(tester);
      expect(find.text('3 个'), findsOneWidget);
      expect(find.text('全栈稳健队'), findsWidgets);

      // Tap inline "对话改" on the first saved mode ("自定义编排器").
      await tester.tap(find.text('对话改').first);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(env.session.isDesigningOrchestrator, isTrue);
      expect(env.session.orchestrator.draft?.mode.id, 'custom-default');
      expect(find.byType(OrchestratorBlueprintCard), findsOneWidget);
    },
  );

  testWidgets(
    'war-room shows 32px team bar, @member quick strip, non-blocking @member direct routing, decision & file diff callbacks',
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
      await tester.pumpAndSettle();

      // 1) Compact single-line 32px Team Bar at top of chat pane.
      final teamBar = find.byKey(const ValueKey('orchestrator-team-bar'));
      expect(teamBar, findsOneWidget);
      expect(tester.getSize(teamBar).height, 32.0);
      expect(
        find.descendant(of: teamBar, matching: find.text('前端开发')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: teamBar, matching: find.text('后端开发')),
        findsOneWidget,
      );

      // 2) Subtle @member quick-mention strip above composer.
      final mentionStrip = find.byKey(
        const ValueKey('orchestrator-mention-strip'),
      );
      expect(mentionStrip, findsOneWidget);
      expect(
        find.descendant(of: mentionStrip, matching: find.text('@后端开发')),
        findsOneWidget,
      );

      // Clicking a quick-mention chip inserts "@后端开发 " without duplicating.
      await tester.tap(
        find.descendant(of: mentionStrip, matching: find.text('@后端开发')),
      );
      await tester.pump();
      expect(_composerController(tester).text, '@后端开发 ');

      await tester.tap(
        find.descendant(of: teamBar, matching: find.text('后端开发')),
      );
      await tester.pump();
      expect(_composerController(tester).text, '@后端开发 ');

      // 3) Direct @member reply works EVEN while coordinator is streaming!
      env.kernel.startStreamingTurn('coord-turn-1');
      await tester.pump();
      expect(env.session.isStreaming, isTrue);

      await _setComposerText(tester, '@后端开发 顺便补一下并发单测');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      // Routed straight to member 'be' without hitting coordinator kernel!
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
      env.kernel.endStreamingTurn('coord-turn-1');
      await tester.pumpAndSettle();

      // 4) Clicking "回复" on a peer message inserts @前端开发 into the composer.
      final replyBtn = find.text('回复');
      await tester.ensureVisible(replyBtn.first);
      await tester.tap(replyBtn.first);
      await tester.pump();
      expect(_composerController(tester).text, '@前端开发 ');
      await _setComposerText(tester, '');

      // 5) Clicking a file path pill routes to ChatScreen's existing diff callback.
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

      // 6) Clicking a decision option resolves it and resumes waiting member.
      final optionFinder = find.textContaining('手机号 60s + 同 IP 每分钟 10 次');
      await tester.ensureVisible(optionFinder.first);
      await tester.tap(optionFinder.first);
      await tester.pumpAndSettle();
      expect(runtime.decisions.single.id, decision.id);
      expect(runtime.decisions.single.isResolved, isTrue);
      expect(runtime.decisions.single.resolvedOptionId, 'phone_and_ip');
      expect(
        env.host.dispatched.any(
          (d) =>
              d.memberId == 'be' &&
              d.message.contains('手机号 60s + 同 IP 每分钟 10 次'),
        ),
        isTrue,
      );

      // 7) Expand a member activity row and send a direct message inline.
      final memberRow = find.byKey(const ValueKey('member-row-header-be'));
      final scrollables = find.descendant(
        of: find.byType(ChatHistoryView),
        matching: find.byType(Scrollable),
      );
      final verticalScrollable = find.byWidgetPredicate(
        (w) =>
            w is Scrollable &&
            (w.axisDirection == AxisDirection.down ||
                w.axisDirection == AxisDirection.up),
      );
      // Scroll to bottom of chat history so the live activity stack is built.
      for (final el in verticalScrollable.evaluate()) {
        final pos = (el as StatefulElement).state as ScrollableState;
        if (pos.position.maxScrollExtent > 0) {
          pos.position.jumpTo(pos.position.maxScrollExtent);
        }
      }
      await tester.pumpAndSettle();
      expect(scrollables, findsWidgets);
      expect(memberRow, findsOneWidget);
      expect(find.text('处理用户补充：顺便补一下并发单测'), findsOneWidget);
      await tester.tap(memberRow);
      await tester.pumpAndSettle();
      final directInput = find.byKey(const ValueKey('member-direct-input-be'));
      await tester.ensureVisible(directInput);
      await tester.enterText(directInput, '加上限流日志');
      await tester.pump();
      final sendDirectBtn = find.byKey(const ValueKey('member-direct-send-be'));
      await tester.ensureVisible(sendDirectBtn);
      await tester.tap(sendDirectBtn);
      await tester.pumpAndSettle();
      expect(
        env.host.dispatched.any(
          (d) =>
              d.memberId == 'be' &&
              d.isUserDirect &&
              d.message == '加上限流日志',
        ),
        isTrue,
      );

      // 8) Auto-heal failover updates Team Bar chip with fallback label.
      await runtime.handleMemberRateLimit('be', reason: 'HTTP 429 rate limit');
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: teamBar, matching: find.text('已替补接力')),
        findsOneWidget,
      );

      // 9) Typing "@" opens member completion menu with orchestrator members.
      await tester.tap(_composerEditor());
      await tester.pump();
      await _setComposerText(tester, '@');
      await tester.pumpAndSettle();
      expect(find.text('@前端开发'), findsWidgets);
    },
  );

  testWidgets(
    'live host design routes intent chips & prompts to kernel without local heuristic duplication, hides stale greeting, and keeps availableAgents synced',
    (tester) async {
      final liveHost = _LiveHostDelegate();
      final env = await _pumpOrchestratorChat(tester, customHost: liveHost);

      // Start design via "+ 新建编排模式…".
      await _openModeMenu(tester);
      await tester.tap(find.text('+ 新建编排模式…'));
      await tester.pumpAndSettle();

      // Onboarding greeting appears initially and ChatHistoryView's actions
      // received the live host's discovered agents (not frozen to const []).
      expect(find.byType(OrchestratorDesignGreetingCard), findsOneWidget);
      final historyView = tester.widget<ChatHistoryView>(
        find.byType(ChatHistoryView),
      );
      expect(
        historyView.orchestratorActions?.availableAgents.map((a) => a.id),
        contains('custom-acp'),
      );

      // Clicking a quick-intent chip routes through ChatSession.send -> kernel
      // with activeModeSystemNote(), WITHOUT injecting a local heuristic draft.
      final intent = OrchestratorRuntime.defaultDesignQuickIntents.first;
      await tester.tap(find.text(intent));
      await tester.pumpAndSettle();

      expect(env.kernel.sentTurns, hasLength(1));
      expect(env.kernel.sentTurns.single.text, intent);
      expect(
        env.kernel.sentTurns.single.notes.join('\n'),
        contains('BaoCode Orchestrator Mode Designer is active'),
      );
      expect(env.session.orchestrator.draft, isNull);
      expect(find.byType(OrchestratorBlueprintCard), findsNothing);
      // Greeting is omitted once _transcript advances so it never floats below
      // the user's message and AI reply.
      expect(find.byType(OrchestratorDesignGreetingCard), findsNothing);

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
      expect(find.byType(OrchestratorBlueprintCard), findsOneWidget);
      expect(find.text('已按本机 Live ACP 搭好方案：'), findsOneWidget);
      expect(find.byType(OrchestratorDesignGreetingCard), findsNothing);

      // Clicking a footer quick-refine chip also routes to the live kernel.
      await tester.ensureVisible(find.text('审查换 Opus'));
      await tester.tap(find.text('审查换 Opus'));
      await tester.pumpAndSettle();
      expect(env.kernel.sentTurns, hasLength(2));
      expect(env.kernel.sentTurns.last.text, '把审查换成 Opus');
      expect(
        env.kernel.sentTurns.last.notes.join('\n'),
        contains('BaoCode Orchestrator Mode Designer is active'),
      );
    },
  );
}
