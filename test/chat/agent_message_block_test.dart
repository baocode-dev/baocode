import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart';
import 'package:baocode/chat/widgets/agent_message_card.dart';
import 'package:baocode/chat/widgets/assistant_text.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/hover_builder.dart';
import 'package:baocode/icons/brand_logos.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:baocode/orchestrator/ui/peer_message_card.dart';

void main() {
  Widget wrap(Widget child, {String? kernelId = 'claude-code'}) => MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(
      body: ChatKernelScope(
        kernelId: kernelId,
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
  );

  testWidgets(
    'outbound and inbound AgentMessageBlock anchor top curved tail & top bare kernel icon with pure content and no hover shift',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          Column(
            children: const [
              AgentMessageBlock(
                direction: AgentMessageDirection.outbound,
                headerKey: ValueKey('out-bubble'),
                preview: '前置实证同步：已实跑全部单测通过',
                bodyBuilder: _buildSampleBody,
              ),
              AgentMessageBlock(
                direction: AgentMessageDirection.inbound,
                headerKey: ValueKey('in-bubble'),
                kernelId: 'codex',
                preview: '嵌套分组表头列宽动态更新丢失响应式',
                bodyBuilder: _buildSampleBody,
              ),
            ],
          ),
        ),
      );

      final outRect = tester.getRect(find.byKey(const ValueKey('out-bubble')));
      final inRect = tester.getRect(find.byKey(const ValueKey('in-bubble')));
      expect(outRect.left, lessThan(inRect.left));
      expect(inRect.right, greaterThan(outRect.right));

      // Top-anchored avatar & row alignment (CrossAxisAlignment.start).
      final rows = tester
          .widgetList<Row>(
            find.descendant(
              of: find.byType(AgentMessageBlock),
              matching: find.byType(Row),
            ),
          )
          .toList();
      expect(rows.every((r) => r.crossAxisAlignment == CrossAxisAlignment.start), isTrue);

      // Zero HoverBuilder inside AgentMessageBlock so hover never changes styles.
      expect(
        find.descendant(
          of: find.byType(AgentMessageBlock),
          matching: find.byType(HoverBuilder),
        ),
        findsNothing,
      );

      // Rounded tail-less UserMessageBubble style decoration (BoxDecoration in
      // default theme, no chat tail).
      final decorations = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(AgentMessageBlock),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .toList();
      expect(decorations, hasLength(2));
      expect(
        decorations.every(
          (d) =>
              d.borderRadius ==
              BorderRadius.circular(AgentMessageBlock.bubbleRadius),
        ),
        isTrue,
      );

      // Bare colored ClaudeColorLogo + OpenAI fallback (no circle background).
      expect(find.byType(ClaudeColorLogo), findsOneWidget);
      final logos = tester
          .widgetList<BrandLogo>(find.byType(BrandLogo))
          .map((b) => b.name)
          .toList();
      expect(logos, ['openai']);

      // Collapsed by default -> tap expands pure body in place without duplicating preview.
      expect(find.text('Full expanded markdown body'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('out-bubble')));
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsOneWidget);
      expect(find.text('前置实证同步：已实跑全部单测通过'), findsNothing);

      // Avatar stays anchored near the top edge after expansion.
      final expandedOutTop =
          tester.getTopLeft(find.byKey(const ValueKey('out-bubble'))).dy;
      final claudeTop = tester.getTopLeft(find.byType(ClaudeColorLogo)).dy;
      expect((claudeTop - expandedOutTop).abs(), lessThan(14));

      // Tapping again collapses back to the single-line preview.
      await tester.tap(find.byKey(const ValueKey('out-bubble')));
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsNothing);
      expect(find.text('前置实证同步：已实跑全部单测通过'), findsOneWidget);
    },
  );

  testWidgets(
    'AgentMessageCard renders pure content only and expands on tap',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          const AgentMessageCard(
            agent: '代码库调研员',
            text:
                '## 调研结论\n全局 `toRaw(` 命中 4 处，仅 `styles-helper.ts:310` 存在风险。\n\n第二段补充细节。',
          ),
          kernelId: 'codex',
        ),
      );

      // No redundant sender header text inside bubble; pure content only.
      expect(find.text('代码库调研员'), findsNothing);
      expect(find.textContaining('全局 toRaw( 命中 4 处'), findsOneWidget);
      expect(find.byType(AssistantText), findsNothing);

      await tester.tap(find.textContaining('全局 toRaw( 命中 4 处'));
      await tester.pump();
      expect(find.byType(AssistantText), findsOneWidget);
    },
  );

  testWidgets(
    'OrchestratorPeerMessageCard renders pure content only (no @target, kind, model, or footer)',
    (tester) async {
      final outboundPost = OrchestratorBoardPost(
        seq: 1,
        from: '指挥官',
        fromAgent: 'claude-code',
        fromModel: 'inherit',
        to: 'all',
        kind: OrchestratorBoardPostKind.align,
        body: '指挥官前置实证同步',
        timestamp: DateTime(2026, 12, 24, 19, 42),
      );
      final inboundPost = OrchestratorBoardPost(
        seq: 2,
        from: '实现开发',
        fromAgent: 'codex',
        fromModel: 'gpt-5.2',
        to: '指挥官',
        kind: OrchestratorBoardPostKind.handoff,
        body: '已完成修复并跑通单测',
        timestamp: DateTime(2026, 12, 24, 19, 46),
      );

      await tester.pumpWidget(
        wrap(
          Column(
            children: [
              OrchestratorPeerMessageCard(post: outboundPost),
              OrchestratorPeerMessageCard(post: inboundPost),
            ],
          ),
        ),
      );

      final blocks = tester
          .widgetList<AgentMessageBlock>(find.byType(AgentMessageBlock))
          .toList();
      expect(blocks[0].direction, AgentMessageDirection.outbound);
      expect(blocks[1].direction, AgentMessageDirection.inbound);

      // Zero redundant metadata chrome in collapsed or expanded state.
      expect(find.text('接口对齐'), findsNothing);
      expect(find.text('交接验收'), findsNothing);
      expect(find.text('看对话'), findsNothing);
      expect(find.text('回复'), findsNothing);
      expect(find.textContaining('claude-code'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('peer-header-1')));
      await tester.pump();
      expect(find.text('看对话'), findsNothing);
      expect(find.text('回复'), findsNothing);
      expect(find.textContaining('claude-code'), findsNothing);
      expect(find.text('指挥官前置实证同步'), findsOneWidget);
    },
  );

  testWidgets(
    'ToolCallRow renders worker orchestrator_post as outbound pure-content single-line bubble',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          const ChatItemView(
            item: ToolCallItem(
              kind: ToolKind.message,
              tool: 'orchestrator_post',
              input: {
                'to': 'all',
                'kind': 'align',
                'body': '已完成接口核对，进入联调阶段',
              },
              target: 'align → all',
            ),
          ),
        ),
      );

      final block = tester.widget<AgentMessageBlock>(
        find.byType(AgentMessageBlock),
      );
      expect(block.direction, AgentMessageDirection.outbound);
      expect(find.text('已完成接口核对，进入联调阶段'), findsOneWidget);
      expect(find.text('接口对齐'), findsNothing);
    },
  );

  test(
    'ChatSession hides non-prefixed orchestrator_post tool calls when timeline projects peer card',
    () async {
      late _DummyKernel kernel;
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => kernel = _DummyKernel(descriptor),
      );
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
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
      addTearDown(() {
        session.dispose();
        store.dispose();
      });

      final mode = store.byId(OrchestratorStore.customDefaultId)!;
      session.orchestrator.selectMode(mode);

      kernel.emitItem(
        'tool-post-1',
        const ToolCallItem(
          kind: ToolKind.message,
          tool: 'orchestrator_post',
          target: 'align → all',
          input: {'to': 'all', 'kind': 'align', 'body': '同步进度'},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      session.orchestrator.postMessage(
        from: '指挥官',
        to: 'all',
        kind: OrchestratorBoardPostKind.align,
        body: '同步进度',
      );

      final items = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ];
      expect(
        items
            .whereType<ToolCallItem>()
            .where((t) => t.tool == 'orchestrator_post'),
        isEmpty,
      );
      expect(
        items.whereType<OrchestratorTimelineChatItem>().where(
          (i) => i.entry is OrchestratorPeerMessageItem,
        ),
        hasLength(1),
      );
    },
  );

  test(
    'OrchestratorRuntimeRegistry resolves bound worker memberId by live sessionId',
    () {
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());
      final runtime = OrchestratorRuntime(store: store);
      addTearDown(() {
        OrchestratorRuntimeRegistry.unregister(runtime);
        runtime.dispose();
        store.dispose();
      });

      OrchestratorRuntimeRegistry.bindWorkerSession(
        runtime,
        'live-worker-sid-42',
        memberId: 'reviewer',
        worktreePath: '/tmp/wt-reviewer',
      );
      expect(
        OrchestratorRuntimeRegistry.resolveWorkerMemberId('live-worker-sid-42'),
        'reviewer',
      );
      OrchestratorRuntimeRegistry.unregister(runtime);
      expect(
        OrchestratorRuntimeRegistry.resolveWorkerMemberId('live-worker-sid-42'),
        isNull,
      );
    },
  );
}

Widget _buildSampleBody(BuildContext context) =>
    const SizedBox(height: 80, child: Text('Full expanded markdown body'));

class _DummyKernel implements AgentKernel {
  _DummyKernel(this.descriptor);

  @override
  final KernelDescriptor descriptor;

  final StreamController<KernelEvent> _events =
      StreamController<KernelEvent>.broadcast();
  int _seq = 0;

  void emitItem(String id, ChatItem item) {
    _events.add(ItemUpserted(++_seq, id, item));
  }

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'dummy-session';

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
  void dispose() {
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => Future<void>.value();
}
