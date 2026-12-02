// Widget verification and offscreen visual showcase for dock panels above
// the composer: pill radius when collapsed / single-row, card radius when
// expanded / multi-row.
// Screenshots are written to $SHOTS (a folder) when set; skipped without it.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/panels/activity_strip.dart';
import 'package:baocode/chat/panels/context_usage_panel.dart';
import 'package:baocode/chat/panels/goal_panel.dart';
import 'package:baocode/chat/panels/health_banner.dart';
import 'package:baocode/chat/panels/interaction_panel.dart';
import 'package:baocode/chat/panels/limit_reset_panel.dart';
import 'package:baocode/chat/panels/mcp_servers_panel.dart';
import 'package:baocode/chat/panels/panel_card.dart';
import 'package:baocode/chat/panels/queue_panel.dart';
import 'package:baocode/chat/panels/reply_suggestion_bar.dart';
import 'package:baocode/chat/panels/todo_panel.dart';
import 'package:baocode/chat/session_links.dart';
import 'package:baocode/chat/todo_board.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/theme/app_theme.dart';
import 'package:baocode/theme/code_font.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _out = Platform.environment['SHOTS'];

Future<void> _fonts(WidgetTester tester) async {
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
    for (final candidate in const [
      '/opt/homebrew/share/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      '/Users/leokun/development/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    ]) {
      if (File(candidate).existsSync()) {
        await load(['MaterialIcons'], candidate);
        break;
      }
    }
    final codicon = FontLoader('codicon')
      ..addFont(rootBundle.load('assets/codicons/codicon.ttf'));
    await codicon.load();
  });
}

Widget _composerStub() {
  return Container(
    height: 44,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    alignment: Alignment.centerLeft,
    decoration: BoxDecoration(
      color: AppColors.bubbleFill,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppColors.bubbleBorder(focused: true)),
    ),
    child: Text(
      '输入消息，按 Enter 发送…',
      style: TextStyle(color: AppColors.textFaint, fontSize: 13),
    ),
  );
}

Widget _sectionTitle(String text) {
  return Padding(
    padding: const EdgeInsets.only(left: 12, bottom: 10),
    child: Text(
      text,
      style: TextStyle(
        color: AppColors.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
      ),
    ),
  );
}

void main() {
  testWidgets(
    'ActivityStrip morphs between pill (single row) and card (expanded)',
    (tester) async {
      final changes = [
        const FileChange(
          path: 'lib/chat/panels/panel_card.dart',
          added: 24,
          removed: 6,
        ),
        const FileChange(
          path: 'lib/chat/panels/activity_strip.dart',
          added: 42,
          removed: 18,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ActivityStrip(
              tasks: const [],
              changes: changes,
              onKeep: () {},
              onUndo: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      BorderRadius? stripRadius() {
        final clip = tester.widget<ClipRRect>(
          find
              .descendant(
                of: find.byType(ActivityStrip),
                matching: find.byType(ClipRRect),
              )
              .first,
        );
        return clip.borderRadius as BorderRadius?;
      }

      expect(stripRadius(), BorderRadius.circular(DockRadius.pill));

      // Tap the files header to expand the ChangeTree.
      await tester.tap(find.text('已更改 2 个文件'));
      await tester.pumpAndSettle();

      expect(stripRadius(), BorderRadius.circular(DockRadius.card));
    },
  );

  testWidgets(
    'collapsed dock bars share identical compact height and font size',
    (tester) async {
      final now = DateTime.now();
      final todoKey = GlobalKey();
      final taskStripKey = GlobalKey();
      final filesStripKey = GlobalKey();
      final goalKey = GlobalKey();
      final limitKey = GlobalKey();

      final board = TodoBoard(const [
        (content: '运行空间级验收流水线', status: 'in_progress'),
        (content: '补充回归单测', status: 'pending'),
      ], TodoBoardPhase.working);
      final task = KernelTask(
        id: 'task-1',
        description: 'Run full-space verify-space pipeline',
        kind: KernelTaskKind.command,
        status: CommandStatus.running,
        startedAt: now.subtract(const Duration(seconds: 42)),
      );
      const changes = [FileChange(path: 'lib/a.dart', added: 10, removed: 2)];
      const goal = KernelGoal('统一顶部面板高度与字号');

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TodoDock(key: todoKey, board: board),
                ActivityStrip(
                  key: taskStripKey,
                  tasks: [task],
                  changes: const [],
                  onKeep: () {},
                ),
                ActivityStrip(
                  key: filesStripKey,
                  tasks: const [],
                  changes: changes,
                  onKeep: () {},
                  onUndo: () {},
                ),
                GoalPanel(
                  key: goalKey,
                  goal: goal,
                  activity: GoalActivity.working,
                  onSet: (_) {},
                  onClear: () {},
                  onDismiss: () {},
                ),
                LimitResetPanel(
                  key: limitKey,
                  resetsAt: now.add(const Duration(hours: 2)),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // TodoDock starts collapsed and wraps its card with EdgeInsets.only(bottom: 8).
      final todoHeight = tester.getSize(find.byKey(todoKey)).height - 8;
      expect(todoHeight, DockBar.height);
      expect(tester.getSize(find.byKey(taskStripKey)).height, DockBar.height);
      expect(tester.getSize(find.byKey(filesStripKey)).height, DockBar.height);
      expect(tester.getSize(find.byKey(goalKey)).height, DockBar.height);
      expect(tester.getSize(find.byKey(limitKey)).height, DockBar.height);

      // Tear down tickers cleanly.
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'interactive cards share height and converged interactive radius',
    (tester) async {
      final interactionKey = GlobalKey();
      final healthKey = GlobalKey();

      const approval = ApprovalRequest(
        id: 'req-1',
        title: '运行命令',
        toolName: 'Bash',
        reason: '执行面板相关单元测试',
        preview: CommandPreview('flutter test'),
      );
      const health = KernelHealth(
        KernelHealthStatus.failed,
        message: '连接代理服务超时，请检查配置后重试',
        detail: 'SocketException',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                InteractionPanel(
                  key: interactionKey,
                  request: approval,
                  onAnswer: (_) {},
                ),
                HealthBanner(
                  key: healthKey,
                  health: health,
                  kernelName: 'Claude Code',
                  onRetry: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Collapse InteractionPanel to its header bar.
      await tester.tap(
        find.descendant(
          of: find.byKey(interactionKey),
          matching: find.text('运行命令'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byKey(interactionKey)).height,
        DockAction.height,
      );
      expect(tester.getSize(find.byKey(healthKey)).height, DockAction.height);

      BorderRadius? radiusOf(Key key) {
        final clip = tester.widget<ClipRRect>(
          find
              .descendant(of: find.byKey(key), matching: find.byType(ClipRRect))
              .first,
        );
        return clip.borderRadius as BorderRadius?;
      }

      expect(
        radiusOf(interactionKey),
        BorderRadius.circular(DockRadius.interactive),
      );
      expect(
        radiusOf(healthKey),
        BorderRadius.circular(DockRadius.interactive),
      );
    },
  );

  testWidgets(
    'dock panels preserve collapse/expand state in memory across conversation switches',
    (tester) async {
      final sessionA = Object();
      final sessionB = Object();

      const changes = [
        FileChange(
          path: 'lib/chat/panels/panel_card.dart',
          added: 8,
          removed: 2,
        ),
      ];
      const goal = KernelGoal('记住各面板折叠状态', lastReason: '检查中');
      const approval = ApprovalRequest(
        id: 'req-switch',
        title: '运行命令',
        toolName: 'Bash',
        reason: '执行回归测试',
        preview: CommandPreview('flutter test'),
      );
      const health = KernelHealth(
        KernelHealthStatus.failed,
        message: '连接失败',
        detail: 'SocketException: connection refused',
      );

      Widget buildFor(Object session) => MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          key: ObjectKey(session),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ActivityStrip(
                stateKey: session,
                tasks: const [],
                changes: changes,
                onKeep: () {},
              ),
              GoalPanel(
                stateKey: session,
                goal: goal,
                activity: GoalActivity.working,
                onSet: (_) {},
                onClear: () {},
                onDismiss: () {},
              ),
              InteractionPanel(
                key: ObjectKey((session, approval)),
                stateKey: session,
                request: approval,
                onAnswer: (_) {},
              ),
              HealthBanner(
                stateKey: session,
                health: health,
                kernelName: 'Claude Code',
                onRetry: () {},
              ),
            ],
          ),
        ),
      );

      // Start on session A: toggle every panel away from its default state.
      await tester.pumpWidget(buildFor(sessionA));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Expand ActivityStrip files, expand GoalPanel, collapse InteractionPanel,
      // and open HealthBanner details.
      await tester.tap(find.text('已更改 1 个文件'));
      await tester.tap(find.text('目标'));
      await tester.tap(find.text('运行命令'));
      await tester.tap(find.text('详细信息'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('panel_card.dart'), findsOneWidget);
      expect(find.textContaining('检查中'), findsOneWidget);
      expect(find.text('允许一次'), findsNothing);
      expect(find.text('SocketException: connection refused'), findsOneWidget);

      // Switch to session B: starts with clean defaults.
      await tester.pumpWidget(buildFor(sessionB));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('panel_card.dart'), findsNothing);
      expect(find.textContaining('检查中'), findsNothing);
      expect(find.text('允许一次'), findsOneWidget);
      expect(find.text('SocketException: connection refused'), findsNothing);

      // Switch back to session A: all four panels keep their in-memory state.
      await tester.pumpWidget(buildFor(sessionA));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('panel_card.dart'), findsOneWidget);
      expect(find.textContaining('检查中'), findsOneWidget);
      expect(find.text('允许一次'), findsNothing);
      expect(find.text('SocketException: connection refused'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('capture dock panels showcase screenshot', (tester) async {
    if (_out == null || _out!.isEmpty) return;

    await _fonts(tester);
    CodeFont.families.value = ['Menlo', 'Roboto'];
    tester.view.physicalSize = const Size(1240, 1020);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final todoBoard = TodoBoard(const [
      (content: '运行空间级验收流水线', status: 'in_progress'),
      (content: '统一顶部面板胶囊与卡片圆角', status: 'pending'),
      (content: '修复切换对话自动展开 todo', status: 'completed'),
      (content: '跳过非相关集成套件', status: 'skipped'),
      (content: '补充回归单测并输出截图', status: 'pending'),
    ], TodoBoardPhase.working);

    final runningTask = KernelTask(
      id: 'task-1',
      description: 'Run full-space verify-space pipeline',
      kind: KernelTaskKind.command,
      status: CommandStatus.running,
      startedAt: now.subtract(const Duration(seconds: 1004)),
    );

    final fileChanges = const [
      FileChange(
        path: 'lib/chat/panels/panel_card.dart',
        added: 28,
        removed: 9,
      ),
      FileChange(
        path: 'lib/chat/panels/activity_strip.dart',
        added: 46,
        removed: 14,
      ),
      FileChange(
        path: 'lib/chat/panels/todo_panel.dart',
        added: 22,
        removed: 7,
      ),
    ];

    final goal = const KernelGoal(
      '所有输入框顶部面板统一大圆角，且展开后圆角过渡自然',
      checks: 2,
      lastReason: '待验证展开态视觉对比',
    );

    final approval = const ApprovalRequest(
      id: 'req-1',
      title: '运行命令',
      toolName: 'Bash',
      reason: '执行面板相关单元测试',
      preview: CommandPreview('flutter test test/chat/todo_panel_test.dart'),
    );

    final health = const KernelHealth(
      KernelHealthStatus.failed,
      message: '连接代理服务超时，请检查配置后重试',
      detail:
          'SocketException: Connection refused (OS Error: Connection refused, errno = 61)\n'
          'at HttpClient.openUrl (dart:_http/http_impl.dart:2842)',
    );

    final queuedMessages = const [
      ('q1', UserMessageItem(text: '顺便帮我检查一下切换对话时 todo 的折叠记忆逻辑')),
      ('q2', UserMessageItem(text: '验证完以后给我发一张暗色模式下的对比截图')),
    ];

    final expandedTodoKey = GlobalKey();
    final expandedFilesStripKey = GlobalKey();
    final expandedGoalKey = GlobalKey();
    final collapsedInteractionKey = GlobalKey();
    final expandedHealthKey = GlobalKey();
    final shotKey = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => RepaintBoundary(
          key: shotKey,
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontFamily: 'Roboto'),
            child: child!,
          ),
        ),
        home: Scaffold(
          backgroundColor: AppColors.conversationSurface,
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left column: collapsed / single-row pills (radius 18)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle(
                        '状态条 · 胶囊 (h=32, r=18)  /  交互卡 (h=44, r=12)',
                      ),
                      TodoDock(board: todoBoard),
                      ActivityStrip(
                        tasks: [runningTask],
                        changes: const [],
                        onKeep: () {},
                      ),
                      const SizedBox(height: 8),
                      ActivityStrip(
                        tasks: const [],
                        changes: fileChanges,
                        onKeep: () {},
                        onUndo: () {},
                      ),
                      const SizedBox(height: 8),
                      GoalPanel(
                        goal: goal,
                        activity: GoalActivity.working,
                        onSet: (_) {},
                        onClear: () {},
                        onDismiss: () {},
                      ),
                      const SizedBox(height: 8),
                      LimitResetPanel(
                        resetsAt: now.add(const Duration(hours: 2)),
                      ),
                      const SizedBox(height: 8),
                      InteractionPanel(
                        key: collapsedInteractionKey,
                        request: approval,
                        onAnswer: (_) {},
                      ),
                      const SizedBox(height: 8),
                      HealthBanner(
                        health: health,
                        kernelName: 'Claude Code',
                        onRetry: () {},
                      ),
                      const SizedBox(height: 10),
                      _composerStub(),
                    ],
                  ),
                ),
                const SizedBox(width: 28),
                // Right column: expanded / multi-row cards (radius 14)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('展开 / 多行态 · 状态卡 (r=14)  /  交互卡 (r=12)'),
                      TodoDock(key: expandedTodoKey, board: todoBoard),
                      ActivityStrip(
                        key: expandedFilesStripKey,
                        tasks: const [],
                        changes: fileChanges,
                        onKeep: () {},
                        onUndo: () {},
                      ),
                      const SizedBox(height: 8),
                      GoalPanel(
                        key: expandedGoalKey,
                        goal: goal,
                        activity: GoalActivity.working,
                        onSet: (_) {},
                        onClear: () {},
                        onDismiss: () {},
                      ),
                      const SizedBox(height: 8),
                      QueuePanel(
                        messages: queuedMessages,
                        onMove: (_, _) {},
                        onEdit: (_) {},
                        onSendNow: (_) {},
                        onRemove: (_) {},
                      ),
                      const SizedBox(height: 8),
                      InteractionPanel(request: approval, onAnswer: (_) {}),
                      const SizedBox(height: 8),
                      HealthBanner(
                        key: expandedHealthKey,
                        health: health,
                        kernelName: 'Claude Code',
                        onRetry: () {},
                      ),
                      const SizedBox(height: 10),
                      _composerStub(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Left column: collapse InteractionPanel into its 44px header bar
    // (TodoDock already starts collapsed).
    await tester.tap(
      find.descendant(
        of: find.byKey(collapsedInteractionKey),
        matching: find.text('运行命令'),
      ),
    );

    // Right column: expand TodoDock, ActivityStrip file tree, GoalPanel, and HealthBanner details.
    await tester.tap(
      find.descendant(
        of: find.byKey(expandedTodoKey),
        matching: find.textContaining('待办'),
      ),
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(expandedFilesStripKey),
        matching: find.text('已更改 3 个文件'),
      ),
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(expandedGoalKey),
        matching: find.text('目标'),
      ),
    );
    await tester.tap(
      find
          .descendant(
            of: find.byKey(expandedHealthKey),
            matching: find.byType(PanelButton),
          )
          .first,
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    final boundary =
        shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final layer = boundary.debugLayer! as OffsetLayer;
      final image = await layer.toImage(
        Offset.zero & boundary.size,
        pixelRatio: 2,
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_out/dock-panels-dark.png')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('capture additional dock panels showcase screenshot', (
    tester,
  ) async {
    if (_out == null || _out!.isEmpty) return;

    await _fonts(tester);
    CodeFont.families.value = ['Menlo', 'Roboto'];
    tester.view.physicalSize = const Size(1240, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final singleSubagent = KernelTask(
      id: 'agent-1',
      description: 'Codebase Researcher · 检查所有顶部面板',
      kind: KernelTaskKind.agent,
      status: CommandStatus.running,
      startedAt: now.subtract(const Duration(seconds: 38)),
    );
    final manySubagents = [
      KernelTask(
        id: 'a-1',
        description: 'Frontend Reviewer · 核对圆角与对齐',
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: now.subtract(const Duration(seconds: 65)),
      ),
      KernelTask(
        id: 'a-2',
        description: 'State Auditor · 检查切对话内存记忆',
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: now.subtract(const Duration(seconds: 44)),
      ),
      KernelTask(
        id: 'a-3',
        description: 'Test Runner · 跑面板回归单测',
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: now.subtract(const Duration(seconds: 21)),
      ),
      KernelTask(
        id: 'a-4',
        description: 'Theme Checker · 对比暗色亮色对比度',
        kind: KernelTaskKind.agent,
        status: CommandStatus.running,
        startedAt: now.subtract(const Duration(seconds: 9)),
      ),
    ];

    const handedWaiting = HandedConversation(
      id: 'conv-2',
      title: '重构远端 SSH 重连流程',
      status: HandedStatus.waiting,
      model: 'Claude Opus 4.6',
    );

    const questionRequest = QuestionRequest(
      id: 'q-req-1',
      title: '需要你的确认',
      questions: [
        Question(
          header: '圆角规范',
          prompt: '交互类卡片收起后的圆角希望采用哪种方案？',
          options: [
            QuestionOption(
              '12px 收敛大圆角（推荐）',
              description: '与下方输入框圆角保持一致，清晰区分状态胶囊与交互卡片',
            ),
            QuestionOption('14px 中等大圆角', description: '与展开后的状态卡片保持同一套圆角参数'),
            QuestionOption('18px 全胶囊', description: '所有单行收起态都做成全圆角胶囊'),
          ],
        ),
        Question(
          header: '验证方式',
          prompt: '确认后是否顺便补充亮色主题截图？',
          options: [
            QuestionOption('补一张亮色主题对比图'),
            QuestionOption('不用，暗色验证完直接提交'),
          ],
        ),
      ],
    );

    const noModelHealth = KernelHealth(
      KernelHealthStatus.failed,
      noModel: true,
    );

    const contextUsage = ContextUsage(
      window: 200000,
      used: 68400,
      segments: [
        ContextSegment('System prompt', 12400),
        ContextSegment('Tools & MCP', 18600),
        ContextSegment('Messages', 37400),
        ContextSegment('Free space', 111600, kind: ContextKind.free),
        ContextSegment('Autocompact buffer', 20000, kind: ContextKind.buffer),
      ],
    );

    const mcpServers = [
      McpServer(
        name: 'baocode',
        status: McpServerStatus.connected,
        version: '1.4.2',
        tools: ['session_list', 'browser_open', 'usage_report'],
      ),
      McpServer(
        name: 'github',
        status: McpServerStatus.needsAuth,
        scope: 'user',
      ),
      McpServer(
        name: 'postgres-readonly',
        status: McpServerStatus.failed,
        error: 'ECONNREFUSED 127.0.0.1:5432',
      ),
    ];

    final collapsedQuestionKey = GlobalKey();
    final shotKey = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => RepaintBoundary(
          key: shotKey,
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontFamily: 'Roboto'),
            child: child!,
          ),
        ),
        home: Scaffold(
          backgroundColor: AppColors.conversationSurface,
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left column: suggestions, subagents, handed, collapsed Q&A, no-model
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('快捷建议 / 子代理 / 委派 / 问答收起 / 未配置模型'),
                      ReplySuggestionBar(
                        suggestions: const [
                          '把亮色主题也截一张',
                          '检查所有面板的切对话记忆',
                          '直接提交这批改动',
                        ],
                        picked: const ['把亮色主题也截一张'],
                        onPick: (_) {},
                        onToggle: (_) {},
                        onSend: (_) {},
                      ),
                      const SizedBox(height: 10),
                      ActivityStrip(
                        tasks: [singleSubagent],
                        changes: const [],
                        detailOf: (_) => 'Reading panel_card.dart',
                        onOpenTask: (_) {},
                        onStopTask: (_) {},
                        onKeep: () {},
                      ),
                      const SizedBox(height: 8),
                      ActivityStrip(
                        tasks: const [],
                        changes: const [],
                        handed: const [handedWaiting],
                        onOpenHanded: (_) {},
                        onKeep: () {},
                      ),
                      const SizedBox(height: 8),
                      ActivityStrip(
                        tasks: manySubagents,
                        changes: const [],
                        detailOf: (t) => switch (t.id) {
                          'a-1' => 'Checking BorderRadius',
                          'a-2' => 'Auditing Expando keys',
                          'a-3' => 'flutter test',
                          _ => 'Comparing contrast',
                        },
                        onOpenTask: (_) {},
                        onStopTask: (_) {},
                        onKeep: () {},
                      ),
                      const SizedBox(height: 10),
                      InteractionPanel(
                        key: collapsedQuestionKey,
                        request: questionRequest,
                        onAnswer: (_) {},
                      ),
                      const SizedBox(height: 8),
                      HealthBanner(
                        health: noModelHealth,
                        kernelName: 'Claude Code',
                        onRetry: () {},
                        onSetUpModel: () {},
                      ),
                      const SizedBox(height: 10),
                      _composerStub(),
                    ],
                  ),
                ),
                const SizedBox(width: 28),
                // Right column: expanded Q&A, ContextUsagePanel, McpServersPanel
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionTitle('交互大卡 · 问答展开 / 上下文用量 / MCP 服务 (r=12)'),
                      InteractionPanel(
                        request: questionRequest,
                        onAnswer: (_) {},
                      ),
                      const SizedBox(height: 8),
                      ContextUsagePanel(usage: contextUsage, onClose: () {}),
                      const SizedBox(height: 8),
                      McpServersPanel(
                        servers: mcpServers,
                        onClose: () {},
                        onRefresh: () {},
                        onSetEnabled: (_, _) {},
                        onReconnect: (_) {},
                        onSignIn: (_) {},
                      ),
                      const SizedBox(height: 10),
                      _composerStub(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    // Collapse left column's QuestionRequest into its 44px interactive header bar.
    await tester.tap(
      find.descendant(
        of: find.byKey(collapsedQuestionKey),
        matching: find.text('需要你的确认'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final boundary =
        shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final layer = boundary.debugLayer! as OffsetLayer;
      final image = await layer.toImage(
        Offset.zero & boundary.size,
        pixelRatio: 2,
      );
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_out/dock-panels-more-dark.png')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    await tester.pumpWidget(const SizedBox());
  });
}
