import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart';
import 'package:baocode/chat/widgets/agent_message_card.dart';
import 'package:baocode/chat/widgets/assistant_text.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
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
    'outbound and inbound AgentMessageBlock render plain-text step rows with directional glyph, colored kernel icon, peer name, model/effort badge, and left-hairline expand',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          Column(
            children: const [
              AgentMessageBlock(
                direction: AgentMessageDirection.outbound,
                headerKey: ValueKey('out-step'),
                peerName: '右搏·拆招',
                modelBadge: 'deepseek-v4.1-flash · XHigh',
                preview: '前置实证同步：已实跑全部单测通过',
                bodyBuilder: _buildSampleBody,
              ),
              AgentMessageBlock(
                direction: AgentMessageDirection.inbound,
                headerKey: ValueKey('in-step'),
                kernelId: 'codex',
                peerName: '左搏·出招',
                modelBadge: 'gpt-5.4-codex · High',
                preview: '嵌套分组表头列宽动态更新丢失响应式',
                bodyBuilder: _buildSampleBody,
              ),
            ],
          ),
        ),
      );

      // Both rows are left-aligned plain-text steps (zero right-aligned chat bubbles).
      final outRect = tester.getRect(find.byKey(const ValueKey('out-step')));
      final inRect = tester.getRect(find.byKey(const ValueKey('in-step')));
      expect((outRect.left - inRect.left).abs(), lessThan(1));

      // Directional glyphs, peer names, and model + effort badges (at row end).
      expect(find.text('↗'), findsOneWidget);
      expect(find.text('↙'), findsOneWidget);
      expect(find.text('右搏·拆招'), findsOneWidget);
      expect(find.text('deepseek-v4.1-flash · XHigh'), findsOneWidget);
      expect(find.text('左搏·出招'), findsOneWidget);
      expect(find.text('gpt-5.4-codex · High'), findsOneWidget);
      // Kernel icon precedes the directional glyph (`[icon] [↗/↙] name ...`).
      expect(
        tester.getRect(find.byType(ClaudeColorLogo)).left,
        lessThan(tester.getRect(find.text('↗')).left),
      );

      // Model info sits at the end of the row, after the preview text, and
      // never shifts horizontally when hovering (chevron slot is reserved).
      final badgeBeforeHover = tester.getRect(
        find.text('deepseek-v4.1-flash · XHigh'),
      );
      expect(
        badgeBeforeHover.left,
        greaterThan(
          tester.getRect(find.text('前置实证同步：已实跑全部单测通过')).left,
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('out-step'))));
      await tester.pump();
      expect(
        tester.getRect(find.text('deepseek-v4.1-flash · XHigh')).left,
        badgeBeforeHover.left,
      );

      // Bare colored ClaudeColorLogo + OpenAI fallback (no circle background).
      expect(find.byType(ClaudeColorLogo), findsOneWidget);
      final logos = tester
          .widgetList<BrandLogo>(find.byType(BrandLogo))
          .map((b) => b.name)
          .toList();
      expect(logos, ['openai']);

      // Collapsed by default -> tap expands body beneath header without hiding header.
      expect(find.text('Full expanded markdown body'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('out-step')));
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsOneWidget);
      expect(find.text('前置实证同步：已实跑全部单测通过'), findsOneWidget);

      // Tapping again collapses cleanly.
      await tester.tap(find.byKey(const ValueKey('out-step')));
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsNothing);
      expect(find.text('前置实证同步：已实跑全部单测通过'), findsOneWidget);
    },
  );

  testWidgets(
    'AgentMessageCard renders plain-text row with peer name and expands on tap',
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

      expect(find.text('↙'), findsOneWidget);
      expect(find.text('代码库调研员'), findsOneWidget);
      expect(find.textContaining('全局 toRaw( 命中 4 处'), findsOneWidget);
      expect(find.byType(AssistantText), findsNothing);

      await tester.tap(find.textContaining('全局 toRaw( 命中 4 处'));
      await tester.pump();
      expect(find.byType(AssistantText), findsOneWidget);
    },
  );

  testWidgets(
    'OrchestratorPeerMessageCard shows colored kernel icon, peer name, short model & effort without redundant kind chrome',
    (tester) async {
      final outboundPost = OrchestratorBoardPost(
        seq: 1,
        from: '指挥官',
        fromAgent: 'claude-code',
        fromModel: '@provider/deepseek-v4.1-flash-zy',
        fromEffort: 'xhigh',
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
        fromEffort: 'high',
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

      // Shows peer name + stripped model + formatted effort, with zero kind/footer chrome.
      expect(find.text('全员'), findsOneWidget);
      expect(find.text('deepseek-v4.1-flash-zy · XHigh'), findsOneWidget);
      expect(find.text('实现开发'), findsOneWidget);
      expect(find.text('gpt-5.2 · High'), findsOneWidget);
      expect(find.text('接口对齐'), findsNothing);
      expect(find.text('交接验收'), findsNothing);
      expect(find.text('看对话'), findsNothing);
      expect(find.text('回复'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('peer-header-1')));
      await tester.pump();
      expect(find.text('指挥官前置实证同步'), findsNWidgets(2));
    },
  );

  testWidgets(
    'ChatSession coalesces consecutive peer posts into OrchestratorPeerMessageGroup (Scheme B)',
    (tester) async {
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (_) => _DummyKernel(descriptor),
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
      session.orchestrator.postMessage(
        from: '指挥官',
        to: '右搏',
        kind: OrchestratorBoardPostKind.align,
        body: '第一条指令',
      );
      session.orchestrator.postMessage(
        from: '右搏',
        to: '指挥官',
        kind: OrchestratorBoardPostKind.reply,
        body: '收到并回复',
      );

      final items = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ];
      final groups = items.whereType<OrchestratorPeerMessageGroupChatItem>();
      expect(groups, hasLength(1));
      expect(groups.single.posts, hasLength(2));

      await tester.pumpWidget(
        wrap(ChatItemView(item: groups.single)),
      );
      // Collapsed by default to one "团队通信 2 条 · 右搏" line.
      expect(find.textContaining('团队通信'), findsOneWidget);
      expect(find.text('第一条指令'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('peer-group-header-1')));
      await tester.pumpAndSettle();
      expect(find.text('第一条指令'), findsOneWidget);
      expect(find.text('收到并回复'), findsOneWidget);

      // Flush the 120ms orchestrator persistence debounce timer before teardown.
      await tester.pump(const Duration(milliseconds: 200));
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
