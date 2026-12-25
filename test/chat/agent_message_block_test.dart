import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:baocode/chat/chat_history_view.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/widgets/agent_message_block.dart';
import 'package:baocode/chat/widgets/agent_message_card.dart';
import 'package:baocode/chat/widgets/assistant_text.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/session_step.dart';
import 'package:baocode/chat/widgets/tool_call_row.dart';
import 'package:baocode/chat/widgets/turn_footer.dart';
import 'package:baocode/icons/brand_logos.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/swarm/swarm_model.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/codicons.dart';

void main() {
  Widget wrap(
    Widget child, {
    String? kernelId = 'claude-code',
    Map<String, String> peerKernels = const {},
    String? modelBadge,
    Map<String, String> peerModels = const {},
    ThemeData? theme,
    Locale locale = const Locale('en'),
    SessionLinkHost? links,
  }) {
    Widget content = ChatKernelScope(
      kernelId: kernelId,
      peerKernels: peerKernels,
      modelBadge: modelBadge,
      peerModels: peerModels,
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
    if (links != null) {
      content = SessionLinks(host: links, child: content);
    }
    return MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: theme ?? ThemeData.dark(),
      home: Scaffold(body: content),
    );
  }

  Finder capsuleContainers() => find.byWidgetPredicate((widget) {
    if (widget is! Container) return false;
    final decoration = widget.decoration;
    return decoration is BoxDecoration &&
        decoration.borderRadius == BorderRadius.circular(999) &&
        decoration.border != null;
  });

  List<String> svgAssetNames(WidgetTester tester, {Finder? within}) {
    final finder = within == null
        ? find.byType(SvgPicture)
        : find.descendant(of: within, matching: find.byType(SvgPicture));
    return [
      for (final svg in tester.widgetList<SvgPicture>(finder))
        if (svg.bytesLoader case SvgAssetLoader(:final assetName)) assetName,
    ];
  }

  testWidgets(
    'outbound and inbound AgentMessageBlock render SessionStep-style rows with leading icon, verb, muted kernel icon, peer name, trailing time, zero bubble, and left-hairline full expand',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          Column(
            children: const [
              AgentMessageBlock(
                direction: AgentMessageDirection.outbound,
                headerKey: ValueKey('out-step'),
                peerName: '右搏·拆招',
                trailingTime: Text('18:31'),
                preview: '前置实证同步：已实跑全部单测通过',
                bodyBuilder: _buildSampleBody,
              ),
              AgentMessageBlock(
                direction: AgentMessageDirection.inbound,
                headerKey: ValueKey('in-step'),
                kernelId: 'codex',
                peerName: '左搏·出招',
                trailingTime: Text('18:39'),
                preview: '嵌套分组表头列宽动态更新丢失响应式',
                bodyBuilder: _buildSampleBody,
              ),
            ],
          ),
          locale: const Locale('zh'),
        ),
      );

      // Both rows are left-aligned plain-text steps with zero capsule/bubbles.
      final outRect = tester.getRect(find.byKey(const ValueKey('out-step')));
      final inRect = tester.getRect(find.byKey(const ValueKey('in-step')));
      expect((outRect.left - inRect.left).abs(), lessThan(1));
      expect(capsuleContainers(), findsNothing);

      // Exact collapsed format: `[↗/↙] 发出(收到)信息 [muted kernel icon] 名称 时间`.
      expect(find.byIcon(Icons.north_east_rounded), findsOneWidget);
      expect(find.byIcon(Icons.south_west_rounded), findsOneWidget);
      expect(find.byType(ChatKernelAvatar), findsNWidgets(2));
      expect(find.text('发出信息'), findsOneWidget);
      expect(find.text('收到信息'), findsOneWidget);
      expect(find.text('右搏·拆招'), findsOneWidget);
      expect(find.text('左搏·出招'), findsOneWidget);
      expect(find.text('18:31'), findsOneWidget);
      expect(find.text('18:39'), findsOneWidget);
      expect(find.textContaining('前置实证同步', findRichText: true), findsNothing);

      // Order: verb (flush left, no leading icon) < kernel icon < peer name < arrow < time.
      final outStep = find.byKey(const ValueKey('out-step'));
      final verbLeft = tester.getRect(find.text('发出信息')).left;
      final kernelLeft = tester
          .getRect(
            find.descendant(
              of: outStep,
              matching: find.byType(ChatKernelAvatar),
            ),
          )
          .left;
      final peerLeft = tester.getRect(find.text('右搏·拆招')).left;
      final arrowLeft = tester
          .getRect(
            find.descendant(
              of: outStep,
              matching: find.byIcon(Icons.north_east_rounded),
            ),
          )
          .left;
      final timeLeft = tester.getRect(find.text('18:31')).left;
      expect((verbLeft - outRect.left).abs(), lessThan(0.5));
      expect(verbLeft, lessThan(kernelLeft));
      expect(kernelLeft, lessThan(peerLeft));
      expect(peerLeft, lessThan(arrowLeft));
      expect(arrowLeft, lessThan(timeLeft));

      // Kernel icon is weakened via Opacity(< 1.0) and peer text is muted.
      final kernelOpacity = tester.widget<Opacity>(
        find
            .ancestor(
              of: find.descendant(
                of: outStep,
                matching: find.byType(ChatKernelAvatar),
              ),
              matching: find.byType(Opacity),
            )
            .first,
      );
      expect(kernelOpacity.opacity, lessThan(0.9));

      // Collapsed by default -> tap expands full message body beneath header.
      expect(find.text('Full expanded markdown body'), findsNothing);
      await tester.tap(outStep);
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsOneWidget);

      // Tapping again collapses cleanly.
      await tester.tap(outStep);
      await tester.pump();
      expect(find.text('Full expanded markdown body'), findsNothing);
    },
  );

  testWidgets(
    'AgentMessageCard renders arrow step row with muted kernel icon, peer name, short time when collapsed, and expands body + full time when tapping row or time',
    (tester) async {
      final sentAt = DateTime(2025, 6, 15, 14, 30, 42);
      await tester.pumpWidget(
        wrap(
          AgentMessageCard(
            agent: '代码库调研员',
            sentAt: sentAt,
            text:
                '## 调研结论\n全局 `toRaw(` 命中 4 处，仅 `styles-helper.ts:310` 存在风险。\n\n第二段补充细节。',
          ),
          kernelId: 'codex',
          locale: const Locale('zh'),
        ),
      );

      expect(find.byIcon(Icons.south_west_rounded), findsOneWidget);
      expect(find.byType(ChatKernelAvatar), findsOneWidget);
      expect(capsuleContainers(), findsNothing);
      expect(find.text('收到信息'), findsOneWidget);
      expect(find.text('代码库调研员'), findsOneWidget);
      expect(find.text('2025-06-15 14:30'), findsOneWidget);
      expect(find.text('2025-06-15 14:30:42'), findsNothing);
      expect(find.byType(AssistantText), findsNothing);

      // Clicking the timestamp itself expands the message and switches to full time.
      await tester.tap(find.text('2025-06-15 14:30'));
      await tester.pump();
      expect(find.byType(AssistantText), findsOneWidget);
      expect(find.text('2025-06-15 14:30:42'), findsOneWidget);
      expect(find.text('2025-06-15 14:30'), findsNothing);

      // Clicking the full timestamp collapses back to short time.
      await tester.tap(find.text('2025-06-15 14:30:42'));
      await tester.pump();
      expect(find.byType(AssistantText), findsNothing);
      expect(find.text('2025-06-15 14:30'), findsOneWidget);
    },
  );

  testWidgets(
    'ToolCallRow renders worker board_post as outbound arrow step row with extracted recipient and expandable full body',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          const ChatItemView(
            item: ToolCallItem(
              kind: ToolKind.message,
              tool: 'board_post',
              input: {'text': '@all 已完成接口核对，进入联调阶段'},
              target: 'board_post',
            ),
          ),
          locale: const Locale('zh'),
        ),
      );

      final block = tester.widget<AgentMessageBlock>(
        find.byType(AgentMessageBlock),
      );
      expect(block.direction, AgentMessageDirection.outbound);
      expect(find.byIcon(Icons.north_east_rounded), findsOneWidget);
      expect(find.byType(ChatKernelAvatar), findsOneWidget);
      expect(capsuleContainers(), findsNothing);
      expect(find.text('发出信息'), findsOneWidget);
      expect(find.text('全员'), findsOneWidget);
      expect(find.text('@all 已完成接口核对，进入联调阶段'), findsNothing);

      await tester.tap(find.text('全员'));
      await tester.pump();
      expect(find.text('@all 已完成接口核对，进入联调阶段'), findsOneWidget);
    },
  );

  test(
    'ChatSession streams native transcript items directly without hidden projection drift',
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
      final session = ChatSession(
        kernel: descriptor,
        kernels: [descriptor],
        kernelContext: const KernelContext(cwd: '/workspace/baocode'),
        historyCount: 0,
        orchestratorHost: NoopOrchestratorHostDelegate(),
        orchestratorBoardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
      );
      addTearDown(session.dispose);

      session.enterOrchestratorMode();

      kernel.emitItem(
        'agent-msg-1',
        const UserMessageItem(
          text: '已完成接口核对',
          fromAgent: '后端',
          fromSession: 'worker-be-1',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final items = [
        for (var i = 0; i < session.itemCount; i++) session.itemAt(i),
      ];
      expect(items.whereType<UserMessageItem>(), hasLength(1));
      expect(items.whereType<UserMessageItem>().single.fromAgent, '后端');
    },
  );

  test(
    'OrchestratorRuntimeRegistry resolves bound worker memberName by live sessionId',
    () {
      final runtime = OrchestratorRuntime(
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
      );
      addTearDown(() {
        OrchestratorRuntimeRegistry.unregister(runtime);
        runtime.dispose();
      });

      OrchestratorRuntimeRegistry.bindWorkerSession(
        runtime,
        'live-worker-sid-42',
        memberName: 'reviewer',
        worktreePath: '/tmp/wt-reviewer',
      );
      expect(
        OrchestratorRuntimeRegistry.resolveWorkerMemberName(
          'live-worker-sid-42',
        ),
        'reviewer',
      );
      OrchestratorRuntimeRegistry.unregister(runtime);
      expect(
        OrchestratorRuntimeRegistry.resolveWorkerMemberName(
          'live-worker-sid-42',
        ),
        isNull,
      );
    },
  );

  group('ChatKernelAvatar & ChatKernelScope resolution', () {
    testWidgets(
      'resolves @plugin:antigravity/... to Antigravity icon (never Claude starburst), @provider/deepseek-... to DeepSeek, and unknown/null to neutral muted sparkle',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const Column(
              children: [
                ChatKernelAvatar(
                  key: ValueKey('agy-gemini'),
                  kernelId: '@plugin:antigravity/gemini-4-neon-xhigh',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('agy-claude'),
                  kernelId: '@plugin:antigravity/claude-opus-4-6',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('deepseek'),
                  kernelId: '@provider/deepseek-v4.1-flash',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('glm'),
                  kernelId: '@zhipu/glm-4.7',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('minimax'),
                  kernelId: '@provider/MiniMax-M2.5',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('qwen'),
                  kernelId: '@provider/qwen3-coder',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('kimi'),
                  kernelId: '@provider/kimi-k2',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('unknown'),
                  kernelId: 'mystery-custom-engine',
                  outbound: false,
                ),
                ChatKernelAvatar(
                  key: ValueKey('null-scope'),
                  outbound: false,
                ),
              ],
            ),
            kernelId: null,
          ),
        );

        // Zero ClaudeColorLogo anywhere!
        expect(find.byType(ClaudeColorLogo), findsNothing);

        // Both Antigravity plugin refs render the Antigravity PNG icon.
        for (final k in const ['agy-gemini', 'agy-claude']) {
          final img = tester.widget<Image>(
            find.descendant(
              of: find.byKey(ValueKey(k)),
              matching: find.byType(Image),
            ),
          );
          expect(
            (img.image as AssetImage).assetName,
            'assets/provider_logos/antigravity.png',
          );
        }

        // Provider models map cleanly to their exact BrandLogo.
        String brandOf(String key) => tester
            .widget<BrandLogo>(
              find.descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byType(BrandLogo),
              ),
            )
            .name;

        expect(brandOf('deepseek'), 'deepseek');
        expect(brandOf('glm'), 'zhipu');
        expect(brandOf('minimax'), 'minimax');
        expect(brandOf('qwen'), 'qwen');
        expect(brandOf('kimi'), 'kimi');

        // Unknown and null kernels render neutral muted Codicons.sparkle.
        for (final k in const ['unknown', 'null-scope']) {
          final icon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(ValueKey(k)),
              matching: find.byType(Icon),
            ),
          );
          expect(icon.icon, Codicons.sparkle);
          expect(icon.color, AppColors.textMuted);
        }
      },
    );

    testWidgets(
      'ChatHistoryView resolves active plugin/provider model over claude-code kernel.id and resolves swarm roster member icons',
      (tester) async {
        late _SelectableModelKernel kernel;
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          create: (_) => kernel = _SelectableModelKernel(
            descriptor,
            options: const [
              KernelOption(
                '@plugin:antigravity/gemini-4-neon-xhigh',
                'Gemini 4 Neon',
                Icons.auto_awesome,
                '',
              ),
              KernelOption(
                '@provider/deepseek-v4.1-flash',
                'DeepSeek V4.1 Flash',
                Icons.hub_outlined,
                '',
              ),
              KernelOption('default', 'Default', Icons.bolt_rounded, ''),
            ],
            selectedId: '@plugin:antigravity/gemini-4-neon-xhigh',
          ),
        );
        final session = ChatSession(
          kernel: descriptor,
          kernels: [descriptor],
          kernelContext: const KernelContext(cwd: '/workspace/baocode'),
          historyCount: 0,
        );
        addTearDown(session.dispose);

        expect(
          ChatHistoryView.resolveSessionKernelId(session),
          'antigravity',
        );

        session.setSwarmForTest(
          const SwarmSnapshot(
            swarmId: 'sw-1',
            title: 'Fix UI',
            members: [
              SwarmMember(
                name: 'coordinator',
                conversationId: 'c-0',
                role: SwarmMemberRole.coordinator,
                status: SwarmMemberStatus.working,
                model: 'gemini-4-neon-xhigh',
              ),
              SwarmMember(
                name: 'core-bus',
                conversationId: 'c-1',
                role: SwarmMemberRole.worker,
                status: SwarmMemberStatus.waiting,
                model: 'gemini-4-neon-xhigh',
              ),
              SwarmMember(
                name: 'app-wiring',
                conversationId: 'c-2',
                role: SwarmMemberRole.worker,
                status: SwarmMemberStatus.waiting,
              ),
              SwarmMember(
                name: 'verifier',
                conversationId: 'c-3',
                role: SwarmMemberRole.worker,
                status: SwarmMemberStatus.waiting,
                model: 'claude-opus-4-6',
              ),
              SwarmMember(
                name: 'codex-auditor',
                conversationId: 'c-4',
                role: SwarmMemberRole.worker,
                status: SwarmMemberStatus.waiting,
                model: 'gpt-5.4-codex',
              ),
            ],
          ),
        );

        kernel.emitItem(
          'm1',
          const UserMessageItem(text: 'Core bus ready', fromAgent: '@core-bus'),
        );
        kernel.emitItem(
          'm2',
          const UserMessageItem(
            text: 'App wiring ready',
            fromAgent: '@app-wiring',
          ),
        );
        kernel.emitItem(
          'm3',
          const UserMessageItem(
            text: 'Verification passed',
            fromAgent: '@verifier',
          ),
        );
        kernel.emitItem(
          'm4',
          const UserMessageItem(
            text: 'Codex audit clean',
            fromAgent: '@codex-auditor',
          ),
        );
        kernel.emitItem(
          's0',
          const ToolCallItem(
            kind: ToolKind.other,
            tool: 'session_new',
            target: 'core-bus',
            input: {'name': 'core-bus'},
          ),
        );
        kernel.emitItem(
          'p1',
          const AssistantTextItem('汇总完成，准备进入下一阶段。'),
        );
        kernel.emitItem(
          'm5',
          const UserMessageItem(text: '收到，准备收尾', fromAgent: '@core-bus'),
        );
        kernel.emitItem(
          'p2',
          const AssistantTextItem('全部完成。'),
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: Scaffold(body: ChatHistoryView(feed: session)),
          ),
        );
        await tester.pumpAndSettle();

        // AgentMessageCard aligns pixel-for-pixel horizontally with SessionStep
        // and AssistantText, and uses step vertical rhythm (0px between steps,
        // 10px beside prose — never the 32px/14px human-turn canyon).
        final sessionRect = tester.getRect(find.byType(SessionStep));
        final sessionIconLeft = tester
            .getRect(
              find.descendant(
                of: find.byType(SessionStep),
                matching: find.byIcon(Codicons.commentDiscussion),
              ),
            )
            .left;
        final firstCardRect = tester.getRect(
          find.byType(AgentMessageCard).first,
        );
        final secondCardRect = tester.getRect(
          find.byType(AgentMessageCard).at(1),
        );
        final fourthCardRect = tester.getRect(
          find.byType(AgentMessageCard).at(3),
        );
        final fifthCardRect = tester.getRect(
          find.byType(AgentMessageCard).at(4),
        );
        final firstProseRect = tester.getRect(find.byType(AssistantText).first);
        final firstFooterRect = tester.getRect(find.byType(TurnFooter).first);
        final secondProseRect = tester.getRect(find.byType(AssistantText).at(1));
        final firstVerbLeft = tester
            .getRect(
              find.descendant(
                of: find.byType(AgentMessageCard).first,
                matching: find.text('收到信息'),
              ),
            )
            .left;
        expect((firstVerbLeft - sessionIconLeft).abs(), lessThan(0.5));
        expect((firstCardRect.left - firstProseRect.left).abs(), lessThan(0.5));
        expect((secondCardRect.top - firstCardRect.bottom).abs(), lessThan(1));
        expect((sessionRect.top - fourthCardRect.bottom).abs(), lessThan(1));
        expect((firstProseRect.top - sessionRect.bottom - 10).abs(), lessThan(1));
        expect(
          (fifthCardRect.top - firstFooterRect.bottom - 10).abs(),
          lessThan(1),
        );
        expect(
          (secondProseRect.top - fifthCardRect.bottom - 10).abs(),
          lessThan(1),
        );

        Finder cardFor(String peer) => find.ancestor(
          of: find.text(peer),
          matching: find.byType(AgentMessageCard),
        );

        // @core-bus & @app-wiring render Antigravity PNG icon, NOT Claude starburst.
        for (final peer in const ['core-bus', 'app-wiring']) {
          expect(
            find.descendant(
              of: cardFor(peer),
              matching: find.byType(ClaudeColorLogo),
            ),
            findsNothing,
          );
          final img = tester.widget<Image>(
            find
                .descendant(of: cardFor(peer), matching: find.byType(Image))
                .first,
          );
          expect(
            (img.image as AssetImage).assetName,
            'assets/provider_logos/antigravity.png',
          );
        }

        // @verifier runs claude-opus-4-6 -> Claude icon.
        expect(
          find.descendant(
            of: cardFor('verifier'),
            matching: find.byType(ClaudeColorLogo),
          ),
          findsOneWidget,
        );

        // @codex-auditor runs gpt-5.4-codex -> OpenAI icon.
        final codexLogo = tester.widget<BrandLogo>(
          find.descendant(
            of: cardFor('codex-auditor'),
            matching: find.byType(BrandLogo),
          ),
        );
        expect(codexLogo.name, 'openai');

        // Switching selected model to DeepSeek provider resolves to deepseek,
        // and 'default' falls back cleanly to claude-code.
        kernel.selectModel('@provider/deepseek-v4.1-flash');
        expect(
          ChatHistoryView.resolveSessionKernelId(session),
          '@provider/deepseek-v4.1-flash',
        );
        kernel.selectModel('default');
        expect(ChatHistoryView.resolveSessionKernelId(session), 'claude-code');
      },
    );

    testWidgets(
      'AgentMessageCard with linked SessionLinks resolves @plugin:antigravity and @provider/deepseek kernel icons cleanly',
      (tester) async {
        final links = _FakeSessionLinkHost({
          'sid-agy': '@plugin:antigravity/gemini-4-neon-xhigh',
          'sid-ds': '@provider/deepseek-v4.1-flash',
        });
        await tester.pumpWidget(
          wrap(
            const Column(
              children: [
                AgentMessageCard(
                  key: ValueKey('card-agy'),
                  agent: 'agy-worker',
                  session: 'sid-agy',
                  text: 'Antigravity worker report',
                ),
                AgentMessageCard(
                  key: ValueKey('card-ds'),
                  agent: 'ds-worker',
                  session: 'sid-ds',
                  text: 'DeepSeek worker report',
                ),
              ],
            ),
            links: links,
            locale: const Locale('zh'),
          ),
        );

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('card-agy')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('card-agy')),
            matching: find.text('agy-worker'),
          ),
          findsOneWidget,
        );
        final dsLogo = tester.widget<BrandLogo>(
          find.descendant(
            of: find.byKey(const ValueKey('card-ds')),
            matching: find.byType(BrandLogo),
          ),
        );
        expect(dsLogo.name, 'deepseek');
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('card-ds')),
            matching: find.text('ds-worker'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('AgentMessageBlock plain-text styling (no bubble)', () {
    testWidgets(
      'renders leading icon, verb, weakened kernel icon, peer name, and trailing time in both light/dark themes with zero capsule',
      (tester) async {
        for (final theme in [ThemeData.dark(), ThemeData.light()]) {
          await tester.pumpWidget(
            wrap(
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AgentMessageBlock(
                    key: ValueKey('inbound-plain'),
                    direction: AgentMessageDirection.inbound,
                    kernelId: '@plugin:antigravity/gemini-4-neon-xhigh',
                    peerName: '@core-bus',
                    trailingTime: Text('18:31'),
                    preview: 'Pause/resume APIs landed',
                    bodyBuilder: _buildSampleBody,
                  ),
                  AgentMessageBlock(
                    key: ValueKey('outbound-plain'),
                    direction: AgentMessageDirection.outbound,
                    kernelId: 'codex',
                    peerName: '@verifier',
                    trailingTime: Text('18:39'),
                    preview: 'Please run final audit',
                    bodyBuilder: _buildSampleBody,
                  ),
                  AgentMessageBlock(
                    key: ValueKey('unnamed-outbound-plain'),
                    direction: AgentMessageDirection.outbound,
                    kernelId: 'deepseek',
                    preview: '@all Broadcast update',
                    bodyBuilder: _buildSampleBody,
                  ),
                ],
              ),
              theme: theme,
              locale: const Locale('zh'),
            ),
          );

          expect(capsuleContainers(), findsNothing);
          expect(find.byIcon(Icons.south_west_rounded), findsOneWidget);
          expect(find.byIcon(Icons.north_east_rounded), findsNWidgets(2));
          expect(find.byType(ChatKernelAvatar), findsNWidgets(3));

          for (final (key, verb, peer) in const [
            ('inbound-plain', '收到信息', 'core-bus'),
            ('outbound-plain', '发出信息', 'verifier'),
            ('unnamed-outbound-plain', '发出信息', null),
          ]) {
            final blockFinder = find.byKey(ValueKey(key));
            expect(
              find.descendant(of: blockFinder, matching: find.text(verb)),
              findsOneWidget,
            );
            if (peer != null) {
              expect(
                find.descendant(of: blockFinder, matching: find.text(peer)),
                findsOneWidget,
              );
            }
            expect(
              find.descendant(
                of: blockFinder,
                matching: find.text('Full expanded markdown body'),
              ),
              findsNothing,
            );
          }
        }
      },
    );
  });

  group('ToolCallRow modern Swarm / SwarmBoard / Orchestrator step rows', () {
    testWidgets(
      'renders Swarm and SwarmBoard rows with modern muted icons, zero amber speakIcon, consistent alignment, and localized EN/ZH labels',
      (tester) async {
        final items = const [
          ToolCallItem(
            kind: ToolKind.message,
            tool: 'SwarmBoard',
            label: 'Read swarm board',
            target: '',
            detail: '#10+',
            input: {'action': 'read', 'since': 10},
          ),
          ToolCallItem(
            kind: ToolKind.agent,
            tool: 'Swarm',
            label: 'Checked swarm status',
            target: '',
            input: {'action': 'status'},
          ),
          ToolCallItem(
            kind: ToolKind.message,
            tool: 'SwarmBoard',
            label: 'Waited on swarm board',
            target: '',
            detail: '#11+',
            input: {'action': 'wait', 'since': 11},
          ),
          ToolCallItem(
            kind: ToolKind.agent,
            tool: 'Swarm',
            label: 'Added swarm worker',
            target: '@core-bus',
            input: {'action': 'add', 'name': 'core-bus'},
          ),
          ToolCallItem(
            kind: ToolKind.agent,
            tool: 'Swarm',
            label: 'Removed swarm worker',
            target: '@core-bus',
            input: {'action': 'kill', 'name': 'core-bus'},
          ),
          ToolCallItem(
            kind: ToolKind.agent,
            tool: 'Swarm',
            label: 'Switched worker model',
            target: '@core-bus → gpt-5.4-codex',
            input: {'action': 'model', 'name': 'core-bus'},
          ),
        ];

        await tester.pumpWidget(
          wrap(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < items.length; i++)
                  ChatItemView(key: ValueKey('step-$i'), item: items[i]),
              ],
            ),
            locale: const Locale('en'),
          ),
        );

        // Zero legacy amber speakIcon anywhere!
        final allSvgs = svgAssetNames(tester);
        expect(allSvgs, isNot(contains(speakIcon)));
        expect(allSvgs, [
          boardReadIcon,
          subagentsIcon,
          scheduleTimerIcon,
          subagentsIcon,
          stopTaskIcon,
          defineSubagentIcon,
        ]);

        // Every SVG icon is tinted with muted AppColors.textMuted (never amber).
        for (final svg in tester.widgetList<SvgPicture>(
          find.byType(SvgPicture),
        )) {
          expect(
            svg.colorFilter,
            ColorFilter.mode(AppColors.textMuted, BlendMode.srcIn),
          );
        }

        // All 6 rows align on the exact same leading X coordinate (no iconless shift).
        final firstSvgLeft = tester
            .getRect(
              find.descendant(
                of: find.byKey(const ValueKey('step-0')),
                matching: find.byType(SvgPicture),
              ),
            )
            .left;
        for (var i = 1; i < items.length; i++) {
          final left = tester
              .getRect(
                find.descendant(
                  of: find.byKey(ValueKey('step-$i')),
                  matching: find.byType(SvgPicture),
                ),
              )
              .left;
          expect((left - firstSvgLeft).abs(), lessThan(0.5));
        }

        // English phrasing + faint detail.
        expect(
          find.text('Read swarm board #10+', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('Checked swarm status', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('Waited on swarm board #11+', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('Added swarm worker @core-bus', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('Removed swarm worker @core-bus', findRichText: true),
          findsOneWidget,
        );

        // Chinese locale renders native localized phrasing instead of hardcoded English.
        await tester.pumpWidget(
          wrap(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < items.length; i++)
                  ChatItemView(key: ValueKey('zh-step-$i'), item: items[i]),
              ],
            ),
            locale: const Locale('zh'),
          ),
        );

        expect(
          find.text('已读取蜂群消息板 #10+', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已查看蜂群状态', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已等待蜂群消息 #11+', findRichText: true),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders board_read and orchestrator_control with matching modern muted icons and clean localized phrasing',
      (tester) async {
        const items = [
          ToolCallItem(
            kind: ToolKind.read,
            tool: 'board_read',
            target: 'since #5',
            input: {'since': 5},
          ),
          ToolCallItem(
            kind: ToolKind.read,
            tool: 'board_read',
            target: 'status',
            input: {'status': true},
          ),
          ToolCallItem(
            kind: ToolKind.other,
            tool: 'orchestrator_control',
            target: 'pause workers',
            input: {'action': 'pause', 'session': 'workers'},
          ),
          ToolCallItem(
            kind: ToolKind.other,
            tool: 'orchestrator_control',
            target: 'resume worker-1',
            input: {'action': 'resume', 'session': 'worker-1'},
          ),
          ToolCallItem(
            kind: ToolKind.other,
            tool: 'orchestrator_control',
            target: 'model worker-1',
            input: {
              'action': 'model',
              'session': 'worker-1',
              'model': 'gpt-5.4-codex',
            },
          ),
          ToolCallItem(
            kind: ToolKind.other,
            tool: 'orchestrator_control',
            target: 'kill worker-1',
            input: {'action': 'kill', 'session': 'worker-1'},
          ),
        ];

        await tester.pumpWidget(
          wrap(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < items.length; i++)
                  ChatItemView(key: ValueKey('orch-$i'), item: items[i]),
              ],
            ),
            locale: const Locale('zh'),
          ),
        );

        expect(
          svgAssetNames(tester, within: find.byKey(const ValueKey('orch-0'))),
          [boardReadIcon],
        );
        expect(
          svgAssetNames(tester, within: find.byKey(const ValueKey('orch-1'))),
          [subagentsIcon],
        );
        expect(
          svgAssetNames(tester, within: find.byKey(const ValueKey('orch-2'))),
          [stopTaskIcon],
        );
        final resumeIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey('orch-3')),
            matching: find.byType(Icon),
          ),
        );
        expect(resumeIcon.icon, Codicons.play);
        expect(resumeIcon.color, AppColors.textMuted);
        expect(
          svgAssetNames(tester, within: find.byKey(const ValueKey('orch-4'))),
          [defineSubagentIcon],
        );
        expect(
          svgAssetNames(tester, within: find.byKey(const ValueKey('orch-5'))),
          [stopTaskIcon],
        );

        expect(
          find.text('已读取消息板 #5+', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已查看团队状态', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已暂停 workers', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已恢复 worker-1', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已切换成员模型 worker-1 → gpt-5.4-codex', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已停止成员 worker-1', findRichText: true),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'board_read suppresses #0+ noise on since:0 and surfaces mine_only/unread_only filters',
      (tester) async {
        const items = [
          ToolCallItem(
            kind: ToolKind.read,
            tool: 'board_read',
            target: 'since #0',
            input: {'since': 0, 'limit': 50},
          ),
          ToolCallItem(
            kind: ToolKind.read,
            tool: 'board_read',
            target: 'board',
            input: {'mine_only': true, 'unread_only': true},
          ),
          ToolCallItem(
            kind: ToolKind.read,
            tool: 'board_read',
            target: 'since #7',
            input: {'since': 7, 'mine_only': true},
          ),
        ];

        await tester.pumpWidget(
          wrap(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < items.length; i++)
                  ChatItemView(key: ValueKey('br-$i'), item: items[i]),
              ],
            ),
            locale: const Locale('zh'),
          ),
        );

        expect(find.textContaining('#0+', findRichText: true), findsNothing);
        expect(
          find.text('已读取消息板 仅与我相关 · 仅未读', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.text('已读取消息板 仅与我相关 #7+', findRichText: true),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'AgentMessageCard prefers authoritative rosterKernel over linkedModel display label and AgentMessageBlock never overflows in narrow panes',
      (tester) async {
        final links = _FakeSessionLinkHost(const {
          'sid-agy': 'Gemini 4 Neon',
        });

        await tester.pumpWidget(
          wrap(
            SessionLinks(
              host: links,
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 200,
                    child: AgentMessageCard(
                      agent: '超长名字的协作节点_worker_alpha_001',
                      session: 'sid-agy',
                      text: '验证窄窗零溢出与插件图标优先级',
                    ),
                  ),
                  SizedBox(
                    width: 360,
                    child: AgentMessageBlock(
                      direction: AgentMessageDirection.outbound,
                      peerName: '超长名字的协作节点_worker_beta_002',
                      trailingTime: Text('18:05'),
                    ),
                  ),
                ],
              ),
            ),
            kernelId: 'claude-code',
            peerKernels: const {'sid-agy': 'antigravity'},
            locale: const Locale('zh'),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(capsuleContainers(), findsNothing);
        final cardImages = tester
            .widgetList<Image>(
              find.descendant(
                of: find.byType(AgentMessageCard),
                matching: find.byType(Image),
              ),
            )
            .map((img) => img.image)
            .whereType<AssetImage>()
            .map((a) => a.assetName)
            .toList();
        expect(cardImages, ['assets/provider_logos/antigravity.png']);
      },
    );
  });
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
  Future<void> get stopped => Future.value();
}

class _SelectableModelKernel extends _DummyKernel implements SelectsModel {
  _SelectableModelKernel(
    super.descriptor, {
    required this.options,
    required String selectedId,
  }) : _selected = selectedId;

  final List<KernelOption> options;
  String _selected;

  void selectModel(String id) {
    _selected = id;
    _events.add(KernelInfoChanged(++_seq));
  }

  @override
  late final KernelChoiceSource model = _FakeChoiceSource(
    optionsProvider: () => options,
    selectedProvider: () => _selected,
    onSelect: selectModel,
  );
}

class _FakeChoiceSource implements KernelChoiceSource {
  _FakeChoiceSource({
    required this.optionsProvider,
    required this.selectedProvider,
    required this.onSelect,
  });

  final List<KernelOption> Function() optionsProvider;
  final String? Function() selectedProvider;
  final void Function(String id) onSelect;

  @override
  List<KernelOption> get options => optionsProvider();

  @override
  String? get selected => selectedProvider();

  @override
  void select(String id) => onSelect(id);
}

class _FakeSessionLinkHost implements SessionLinkHost {
  _FakeSessionLinkHost(this._models);

  final Map<String, String> _models;
  final ChangeNotifier _statuses = ChangeNotifier();

  @override
  String? titleOf(String id) => id;

  @override
  HandedStatus? statusOf(String id) => HandedStatus.done;

  @override
  String? modelOf(String id) => _models[id];

  @override
  Listenable get statuses => _statuses;

  @override
  void open(String id) {}

  @override
  ValueListenable<List<HandedConversation>> handedFrom(ChatSession session) =>
      ValueNotifier(const []);
}
