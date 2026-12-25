import 'package:baocode/chat/chat_feed.dart';
import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer_draft.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/widgets/fold_line.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/ui/orchestrator_cards.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestFeed extends ChangeNotifier implements ChatFeed {
  _TestFeed(this.items);

  List<ChatItem> items;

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

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SizedBox(width: 720, child: child),
        ),
      ),
    );

void main() {
  testWidgets(
    'opening split contract card displays roles, file scopes, and adjust action',
    (tester) async {
      var adjusted = false;
      String? openedPath;
      final contract = OrchestratorContract(
        id: 'c1',
        modeName: '全栈稳健队',
        title: '开局分工契约（2 路并行开发 + 1 路只读审查）',
        coordinatorLabel: '当前主模型',
        createdAt: DateTime(2026, 12, 24, 15, 18),
        entries: const [
          OrchestratorContractEntry(
            memberId: 'fe',
            roleName: '前端开发',
            scopeSummary: '手机号输入与 60s 倒计时',
            filesOwned: ['lib/auth/login_phone_view.dart'],
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
          OrchestratorContractEntry(
            memberId: 'be',
            roleName: '后端开发',
            scopeSummary: '发码与频控接口',
            filesOwned: ['lib/auth/sms_service.dart'],
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
          ),
        ],
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorContractCard(
            contract: contract,
            onAdjustContract: () => adjusted = true,
            onOpenFileDiff: (path) => openedPath = path,
          ),
        ),
      );

      // Collapsed by default to one plain-text summary row with no trailing
      // action buttons beside the fold chevron.
      expect(find.textContaining('已分工'), findsOneWidget);
      expect(find.textContaining('2 个角色 · 前端开发、后端开发'), findsOneWidget);
      expect(find.text('调整分工'), findsNothing);
      expect(find.text('lib/auth/sms_service.dart'), findsNothing);

      // Tap header to expand roles, models, and file scopes.
      await tester.tap(find.byKey(const ValueKey('contract-header-c1')));
      await tester.pumpAndSettle();
      expect(find.text('前端开发'), findsOneWidget);
      expect(find.text('claude-sonnet-4-6'), findsOneWidget);
      expect(find.text('调整分工'), findsNothing);
      expect(adjusted, isFalse);

      await tester.tap(find.text('lib/auth/sms_service.dart'));
      expect(openedPath, 'lib/auth/sms_service.dart');
    },
  );

  testWidgets(
    'peer message card renders inline code, reply callback, and file diff pill',
    (tester) async {
      String? replyTarget;
      String? diffPath;
      final post = OrchestratorBoardPost(
        seq: 4,
        from: '审查验收',
        fromAgent: 'Antigravity',
        fromModel: 'gemini-4-neon-high',
        to: '后端开发',
        kind: OrchestratorBoardPostKind.reviewReject,
        body: '后端查出 **并发漏洞**：`lib/auth/sms_service.dart:84` 未加原子锁。',
        files: const [
          OrchestratorFileRef(
            path: 'lib/auth/sms_service.dart',
            added: 94,
            removed: 12,
          ),
        ],
        timestamp: DateTime(2026, 12, 24, 15, 22),
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorPeerMessageCard(
            post: post,
            onReply: (who) => replyTarget = who,
            onOpenFileDiff: (path) => diffPath = path,
          ),
        ),
      );

      expect(
        find.textContaining('lib/auth/sms_service.dart:84'),
        findsOneWidget,
      );
      // Pure content single-line bubble: no redundant header/footer chrome or
      // file pills until expanded.
      expect(find.text('打回修改'), findsNothing);
      expect(find.text('看对话'), findsNothing);
      expect(find.text('回复'), findsNothing);
      expect(find.textContaining('(+94 -12)'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('peer-header-4')));
      await tester.pump();
      expect(find.textContaining('(+94 -12)'), findsOneWidget);
      await tester.tap(find.textContaining('(+94 -12)'));
      expect(diffPath, 'lib/auth/sms_service.dart');
      expect(replyTarget, isNull);
    },
  );

  testWidgets(
    'file pill falls back to FileOpenScope diff viewer when onOpenFileDiff is null',
    (tester) async {
      FileOpenRequest? opened;
      final existence = FileExistence(null);
      addTearDown(existence.dispose);

      final post = OrchestratorBoardPost(
        seq: 5,
        from: '前端开发',
        fromAgent: 'Claude Code',
        fromModel: 'claude-sonnet-4-6',
        to: '审查验收',
        kind: OrchestratorBoardPostKind.handoff,
        body: '已完成，请查。',
        files: const [
          OrchestratorFileRef(
            path: 'lib/auth/login_phone_view.dart',
            added: 118,
            removed: 9,
          ),
        ],
        timestamp: DateTime(2026, 12, 24, 15, 20),
      );

      await tester.pumpWidget(
        FileOpenScope(
          root: '/repo',
          existence: existence,
          onOpen: (req) => opened = req,
          child: _wrap(OrchestratorPeerMessageCard(post: post)),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('peer-header-5')));
      await tester.pump();
      await tester.tap(find.textContaining('login_phone_view.dart'));
      expect(opened, isNotNull);
      expect(opened!.path, '/repo/lib/auth/login_phone_view.dart');
      expect(opened!.diff, isTrue);
    },
  );

  testWidgets(
    'collapsible member activity row expands traces and sends direct message',
    (tester) async {
      String? sentMemberId;
      String? sentText;
      final member = OrchestratorMemberState(
        id: 'be',
        name: '后端开发',
        role: '后端接口',
        agentId: 'codex',
        agentLabel: 'Codex',
        model: 'gpt-5.4-codex',
        status: OrchestratorMemberStatus.working,
        currentActivity: '正在运行 dart test test/auth/sms_service_test.dart',
        editedFilesCount: 3,
        elapsed: const Duration(seconds: 22),
        traces: [
          OrchestratorTraceEntry(
            kind: 'edit',
            detail: 'lib/auth/sms_service.dart (+78 -10)',
            timestamp: DateTime(2026, 12, 24, 15, 19),
          ),
          OrchestratorTraceEntry(
            kind: 'run',
            detail: 'dart test test/auth/sms_service_test.dart → 10 passed',
            timestamp: DateTime(2026, 12, 24, 15, 20),
          ),
        ],
      );

      await tester.pumpWidget(
        _wrap(
          OrchestratorMemberActivityRow(
            member: member,
            onDirectMessage: (id, text) {
              sentMemberId = id;
              sentText = text;
            },
          ),
        ),
      );

      // Collapsed initially: single compact line, traces hidden
      expect(find.text('后端开发'), findsOneWidget);
      expect(find.text('改 3 文件 · 22s'), findsOneWidget);
      expect(find.byKey(const ValueKey('member-row-detail-be')), findsNothing);

      // Tap header to expand inline
      await tester.tap(find.byKey(const ValueKey('member-row-header-be')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('member-row-detail-be')),
        findsOneWidget,
      );
      expect(find.text('[edit]'), findsOneWidget);
      expect(find.text('[run]'), findsOneWidget);

      // Enter and send direct message
      await tester.enterText(
        find.byKey(const ValueKey('member-direct-input-be')),
        '把 IP 限流改成每分钟 10 次',
      );
      await tester.tap(find.byKey(const ValueKey('member-direct-send-be')));
      await tester.pump();

      expect(sentMemberId, 'be');
      expect(sentText, '把 IP 限流改成每分钟 10 次');
      // Input cleared after sending
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('member-direct-input-be')),
      );
      expect(field.controller?.text, isEmpty);
    },
  );

  testWidgets(
    'auto-heal strip, human decision card selection & resolution, and delivery ledger',
    (tester) async {
      OrchestratorDecisionOption? pickedOption;
      String? customMention;
      String? openedDeliveryFile;

      final heal = OrchestratorAutoHealEvent(
        id: 'h1',
        memberId: 'be',
        memberName: '后端开发',
        fromAgent: 'Codex',
        fromModel: 'gpt-5.4-codex',
        toAgent: 'Claude Code',
        toModel: 'claude-sonnet-4-6',
        reason: '触发限流',
        timestamp: DateTime(2026, 12, 24, 15, 22),
      );

      var decision = OrchestratorDecisionRequest(
        id: 'd1',
        title: '需要你拍板 · 审查与后端等待口径',
        topic: '短信防刷策略',
        question: '短信频控按哪种口径做？',
        requestedBy: '后端开发',
        customMentionTarget: '后端开发',
        timestamp: DateTime(2026, 12, 24, 15, 22),
        options: const [
          OrchestratorDecisionOption(
            id: 'both',
            label: '手机号 60s 一次 + 同 IP 每分钟 10 次',
            recommended: true,
          ),
          OrchestratorDecisionOption(id: 'phone_only', label: '仅按手机号 60s 一次'),
        ],
      );

      final delivery = OrchestratorDeliverySummary(
        id: 'del1',
        headline: '已完成并合并到当前分支',
        highlights: const [
          '**前端**：登录页新增手机号验证码输入与 60s 倒计时。',
          '**后端**：完成原子并发锁与防刷策略。',
        ],
        files: const [
          OrchestratorFileRef(
            path: 'lib/auth/sms_service.dart',
            added: 94,
            removed: 12,
          ),
        ],
        ledger: const [
          OrchestratorRoleLedgerEntry(
            memberName: '前端开发',
            modelSummary: 'claude-sonnet-4-6',
            duration: Duration(seconds: 42),
          ),
          OrchestratorRoleLedgerEntry(
            memberName: '后端开发',
            modelSummary: 'gpt-5.4-codex→claude-sonnet-4-6',
            duration: Duration(minutes: 1, seconds: 8),
          ),
        ],
        timestamp: DateTime(2026, 12, 24, 15, 26),
        testsPassed: 28,
        testsTotal: 28,
        branchesCleaned: true,
      );

      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                OrchestratorAutoHealStrip(event: heal),
                const SizedBox(height: 10),
                OrchestratorDecisionCard(
                  request: decision,
                  onSelectOption: (opt) {
                    pickedOption = opt;
                    setState(() {
                      decision = decision.copyWith(
                        resolvedOptionId: opt.id,
                        resolvedAnswer: opt.label,
                        resolvedAt: DateTime(2026, 12, 24, 15, 23),
                      );
                    });
                  },
                  onCustomReply: (who) => customMention = who,
                ),
                const SizedBox(height: 10),
                OrchestratorDeliveryCard(
                  summary: delivery,
                  onOpenFileDiff: (path) => openedDeliveryFile = path,
                ),
              ],
            ),
          ),
        ),
      );

      // Auto-heal strip
      expect(find.text('自动替补已接力'), findsOneWidget);
      expect(
        find.textContaining('Claude Code / claude-sonnet-4-6'),
        findsOneWidget,
      );

      // Custom mention option before resolving
      await tester.tap(find.byKey(const ValueKey('decision-custom-d1')));
      expect(customMention, '后端开发');

      // Recommended suffix shown & clicking option turns card into resolved state
      expect(find.text('手机号 60s 一次 + 同 IP 每分钟 10 次（推荐）'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('decision-opt-d1-both')));
      await tester.pump();
      expect(pickedOption?.id, 'both');
      expect(find.text('✓ 已拍板 · 团队继续推进'), findsOneWidget);
      expect(find.text('你的决定：手机号 60s 一次 + 同 IP 每分钟 10 次'), findsOneWidget);
      expect(find.byKey(const ValueKey('decision-opt-d1-both')), findsNothing);

      // Delivery & ledger step row: collapsed by default to one plain-text line.
      expect(find.textContaining('已完成'), findsOneWidget);
      expect(find.textContaining('已完成并合并到当前分支'), findsOneWidget);
      expect(find.textContaining('28/28 tests · 临时分支已清理'), findsOneWidget);
      expect(
        find.text('后端开发: gpt-5.4-codex→claude-sonnet-4-6 · 1m08s'),
        findsNothing,
      );

      // Expanding reveals ledger and clickable changed file pills.
      await tester.tap(find.byKey(const ValueKey('delivery-header-del1')));
      await tester.pumpAndSettle();
      expect(
        find.text('后端开发: gpt-5.4-codex→claude-sonnet-4-6 · 1m08s'),
        findsOneWidget,
      );
      await tester.tap(find.textContaining('sms_service.dart'));
      expect(openedDeliveryFile, 'lib/auth/sms_service.dart');
    },
  );

  testWidgets(
    'ChatHistoryView wires OrchestratorChatActions and keeps orchestrator cards unfolded',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      String? mentioned;
      String? directMember;
      String? directText;
      final expandedIds = <String>{};

      final member = OrchestratorMemberState(
        id: 'fe',
        name: '前端开发',
        role: '前端界面',
        agentId: 'claude-code',
        agentLabel: 'Claude Code',
        model: 'claude-sonnet-4-6',
        status: OrchestratorMemberStatus.working,
        currentActivity: '编写倒计时组件',
        editedFilesCount: 2,
        elapsed: const Duration(seconds: 18),
        traces: [
          OrchestratorTraceEntry(
            kind: 'read',
            detail: 'lib/auth/login_page.dart',
            timestamp: DateTime(2026, 12, 24, 15, 19),
          ),
        ],
      );

      final feed = _TestFeed([
        UserMessageItem(
          text: '给登录页加手机号验证码登录',
          worked: const Duration(seconds: 40),
        ),
        OrchestratorTimelineChatItem(
          OrchestratorPeerMessageItem(
            id: 'p1',
            timestamp: DateTime(2026, 12, 24, 15, 18),
            post: OrchestratorBoardPost(
              seq: 1,
              from: '前端开发',
              fromAgent: 'Claude Code',
              fromModel: 'claude-sonnet-4-6',
              to: '后端开发',
              kind: OrchestratorBoardPostKind.align,
              body: '错误码字段怎么定？',
              timestamp: DateTime(2026, 12, 24, 15, 18),
            ),
          ),
        ),
        OrchestratorMemberActivityChatItem(member),
        const AssistantTextItem('团队正在协作推进。', finalReply: true),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ChatHistoryView(
                feed: feed,
                orchestratorActions: OrchestratorChatActions(
                  onMentionMember: (who) => mentioned = who,
                  onDirectMessageMember: (id, text) {
                    directMember = id;
                    directText = text;
                  },
                  isMemberExpanded: expandedIds.contains,
                  onToggleMemberExpanded: (id) {
                    setState(() {
                      if (!expandedIds.remove(id)) expandedIds.add(id);
                    });
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Orchestrator cards stay visible even when the turn has a work fold.
      expect(find.text('错误码字段怎么定？'), findsOneWidget);
      expect(find.text('编写倒计时组件'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('peer-header-1')));
      await tester.pump();
      expect(find.text('错误码字段怎么定？'), findsNWidgets(2));
      expect(mentioned, isNull);

      // Expand member row via controlled actions and type into inline TextField
      // inside ChatHistoryView (verifies OwnSelection doesn't lose focus).
      await tester.tap(find.byKey(const ValueKey('member-row-header-fe')));
      await tester.pumpAndSettle();
      expect(find.text('[read]'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('member-direct-input-fe')),
        '按钮用主题强调色',
      );
      await tester.tap(find.byKey(const ValueKey('member-direct-send-fe')));
      await tester.pump();
      expect(directMember, 'fe');
      expect(directText, '按钮用主题强调色');
    },
  );

  testWidgets(
    'all war-room cards render without overflow at narrow 360px width in light theme',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(8),
              child: SizedBox(
                width: 344,
                child: Column(
                  children: [
                    OrchestratorContractCard(
                      contract: OrchestratorContract(
                        id: 'c-narrow',
                        modeName: '自定义编排器',
                        title: '开局分工契约',
                        coordinatorLabel: '当前主模型',
                        createdAt: DateTime(2026, 12, 24, 15, 18),
                        entries: const [
                          OrchestratorContractEntry(
                            memberId: 'fe',
                            roleName: '前端开发',
                            scopeSummary: '页面状态管理',
                            filesOwned: ['lib/auth/login_phone_view.dart'],
                            agentLabel: 'Claude Code',
                            model: 'claude-sonnet-4-6',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    OrchestratorMemberActivityRow(
                      member: const OrchestratorMemberState(
                        id: 'be-narrow',
                        name: '后端接口开发',
                        role: '后端',
                        agentId: 'antigravity',
                        agentLabel: 'Antigravity',
                        model: 'gemini-4-neon-high',
                        status: OrchestratorMemberStatus.working,
                        currentActivity: '正在运行一个非常长的单测命令名称验证省略行为',
                        editedFilesCount: 4,
                        elapsed: Duration(minutes: 2, seconds: 5),
                      ),
                    ),
                    const SizedBox(height: 8),
                    OrchestratorPeerMessageCard(
                      post: OrchestratorBoardPost(
                        seq: 9,
                        from: '审查验收',
                        fromAgent: 'Antigravity',
                        fromModel: 'gemini-4-neon-high',
                        to: '指挥官',
                        kind: OrchestratorBoardPostKind.reviewPass,
                        body: '全量 28/28 测试通过，可以合并。',
                        timestamp: DateTime(2026, 12, 24, 15, 25),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('全量 28/28 测试通过，可以合并。'), findsOneWidget);
    },
  );

  testWidgets(
    'ChatHistoryView renders only one TurnFooter at the final answer instead of repeating under intermediate orchestrator status replies',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final feed = _TestFeed([
        UserMessageItem(
          text: '研究先有鸡还是先有蛋',
          sentAt: DateTime(2026, 12, 25, 10, 25),
          worked: const Duration(seconds: 14),
        ),
        OrchestratorTimelineChatItem(
          OrchestratorContractItem(
            id: 'c1',
            timestamp: DateTime(2026, 12, 25, 10, 25, 1),
            contract: OrchestratorContract(
              id: 'c1',
              modeName: '左右脑互博',
              title: '开局分工契约',
              coordinatorLabel: '指挥官',
              createdAt: DateTime(2026, 12, 25, 10, 25, 1),
              entries: const [
                OrchestratorContractEntry(
                  memberId: 'left',
                  roleName: '左搏·出招',
                  scopeSummary: '先出立场',
                  filesOwned: [],
                  agentLabel: 'Claude Code',
                  model: 'deepseek-v4.1-flash',
                  effort: 'xhigh',
                ),
              ],
            ),
          ),
        ),
        AssistantTextItem(
          '左搏·出招已出动，先给出立场与论证。',
          at: DateTime(2026, 12, 25, 10, 25, 14),
          finalReply: true,
        ),
        OrchestratorTimelineChatItem(
          OrchestratorPeerMessageItem(
            id: 'p1',
            timestamp: DateTime(2026, 12, 25, 10, 25, 20),
            post: OrchestratorBoardPost(
              seq: 1,
              from: '左搏·出招',
              fromAgent: 'claude-code',
              fromModel: 'deepseek-v4.1-flash',
              fromEffort: 'xhigh',
              to: '指挥官',
              kind: OrchestratorBoardPostKind.align,
              body: '结论：先有蛋。',
              timestamp: DateTime(2026, 12, 25, 10, 25, 20),
            ),
          ),
        ),
        AssistantTextItem(
          '右搏·拆招已出动，正在挑漏洞。',
          at: DateTime(2026, 12, 25, 10, 25, 25),
          finalReply: true,
        ),
        OrchestratorTimelineChatItem(
          OrchestratorPeerMessageItem(
            id: 'p2',
            timestamp: DateTime(2026, 12, 25, 10, 25, 30),
            post: OrchestratorBoardPost(
              seq: 2,
              from: '右搏·拆招',
              fromAgent: 'claude-code',
              fromModel: 'deepseek-v4.1-flash-zy',
              fromEffort: 'xhigh',
              to: '指挥官',
              kind: OrchestratorBoardPostKind.reviewReject,
              body: '羊膜卵不等同鸡蛋。',
              timestamp: DateTime(2026, 12, 25, 10, 25, 30),
            ),
          ),
        ),
        AssistantTextItem(
          '最终结论：卵先于鸡，日常语义由定义锁定。',
          at: DateTime(2026, 12, 25, 10, 25, 45),
          finalReply: true,
        ),
      ]);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(body: ChatHistoryView(feed: feed)),
        ),
      );
      await tester.pumpAndSettle();

      // Only ONE TurnFooter for the whole orchestration turn, placed at the end!
      expect(find.byType(TurnFooter), findsOneWidget);
    },
  );

  testWidgets(
    'orchestrated member conversation suppresses all TurnFooter and work summary folds while live, then shows a single combined TurnFooter once stopped',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final feed = _TestFeed([
        UserMessageItem(
          text: '评估蓝鲸平台技术债与代码质量',
          sentAt: DateTime(2026, 12, 25, 10, 41),
          worked: const Duration(minutes: 2, seconds: 7),
          usage: const TurnUsage(
            inputTokens: 500000,
            outputTokens: 90760,
            tokensPerSecond: 193.64,
            costUsd: 0.096,
          ),
        ),
        const ToolCallItem(
          kind: ToolKind.command,
          target: 'Tech debt markers and TS strictness signals',
        ),
        const ThinkingItem(text: 'Check strictness', tokens: 10, seconds: 1),
        const ToolCallItem(
          kind: ToolKind.command,
          target: 'bw-go docs and tests style',
        ),
        const ThinkingItem(text: 'Summarize', tokens: 10, seconds: 1),
        UserMessageItem(
          fromAgent: '右搏·拆招',
          text: '#1 [align] 右搏·拆招 (claude-code/deepseek) → all: 补充前端现状',
          sentAt: DateTime(2026, 12, 25, 10, 43),
          worked: const Duration(minutes: 1, seconds: 6),
          usage: const TurnUsage(
            inputTokens: 100000,
            outputTokens: 10000,
            tokensPerSecond: 180.0,
            costUsd: 0.02,
          ),
        ),
        const ToolCallItem(kind: ToolKind.command, target: 'check 1'),
        const ToolCallItem(kind: ToolKind.command, target: 'check 2'),
        const ThinkingItem(text: 'Final verdict', tokens: 10, seconds: 7),
        AssistantTextItem(
          '已完成评估并把完整报告发到团队 board (seq=2, to=all)。',
          at: DateTime(2026, 12, 25, 10, 44),
          finalReply: true,
        ),
      ]);
      addTearDown(feed.dispose);

      // While orchestration is still live (not stopped): no TurnFooter and no
      // premature WorkFoldLine summary anywhere in the member conversation.
      final runtime = OrchestratorRuntime();
      addTearDown(runtime.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: ChatHistoryView(
              feed: feed,
              orchestratorRuntime: runtime,
              orchestratorLive: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TurnFooter), findsNothing);
      expect(find.byType(WorkFoldLine), findsNothing);

      // Once orchestration stops/completes: exactly ONE combined TurnFooter at
      // the final reply, never an intermediate TurnFooter above the peer message.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: ChatHistoryView(
              feed: feed,
              orchestratorRuntime: runtime,
              orchestratorLive: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TurnFooter), findsOneWidget);
      final footer = tester.widget<TurnFooter>(find.byType(TurnFooter));
      expect(footer.worked, const Duration(minutes: 3, seconds: 13));
    },
  );
}
