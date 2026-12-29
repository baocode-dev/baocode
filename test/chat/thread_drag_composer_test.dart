import 'dart:io';

import 'package:bao_markdown/bao_markdown.dart';
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_screen.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/composer/composer.dart';
import 'package:baocode/chat/composer/composer_controller.dart';
import 'package:baocode/chat/composer/composer_embeds.dart';
import 'package:baocode/chat/composer/file_drop.dart';
import 'package:baocode/chat/composer/session_drop.dart';
import 'package:baocode/chat/widgets/user_message_bubble.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/mock_claude_code_transport.dart';
import 'package:baocode/kernel/codex/codex_kernel.dart';
import 'package:baocode/kernel/codex/mock_codex_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/workspace/chat_grid.dart';
import 'package:baocode/workspace/chat_grid_view.dart';
import 'package:baocode/workspace/orchestrator_session_bridge.dart';
import 'package:baocode/workspace/pane_tabs.dart';
import 'package:baocode/workspace/session_tools.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sidebar_test.dart'
    show
        KeptCatalog,
        clickChat,
        inSidebar,
        kept,
        keptThread,
        multiSelectKey,
        pumpKept;

Finder pane(String title) => find.byWidgetPredicate(
  (widget) => widget is ChatScreen && widget.title == title,
);

Finder composerIn(Finder scope) =>
    find.descendant(of: scope, matching: find.byType(ChatComposer));

ComposerController controllerIn(WidgetTester tester, Finder scope) =>
    tester
            .widget<MarkdownEditor>(
              find.descendant(
                of: composerIn(scope),
                matching: find.byType(MarkdownEditor),
              ),
            )
            .controller
        as ComposerController;

String contentOf(ComposerController controller) => [
  for (final piece in composerPieces(controller.text))
    switch (piece) {
      ComposerEmbed(type: ComposerGhostEmbed.type, :final data) =>
        '{ghost $data}',
      final ComposerEmbed embed => '{${embed.plainText}}',
      final text => '$text',
    },
].join();

Finder gridPreview() => find.descendant(
  of: find.byType(ChatGridView),
  matching: find.byType(AnimatedPositioned),
);

Future<TestGesture> startSidebarDrag(
  WidgetTester tester,
  String title, {
  int pointer = 21,
}) async {
  final gesture = await tester.startGesture(
    tester.getCenter(inSidebar(find.text(title))),
    kind: PointerDeviceKind.mouse,
    pointer: pointer,
  );
  await gesture.moveBy(const Offset(12, 0));
  await tester.pump();
  return gesture;
}

class _CapturingKernel
    with KernelEventSource
    implements AgentKernel, ExposesSdkTools {
  _CapturingKernel(this.descriptor, this.context, {this.exposesSdkTools = true})
    : _sessionId = context.resume?.id;

  @override
  final KernelDescriptor descriptor;
  final KernelContext context;
  @override
  final bool exposesSdkTools;
  final String? _sessionId;
  final List<KernelTurn> sent = [];

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => _sessionId;

  @override
  void send(KernelTurn turn) {
    sent.add(turn);
    emit(
      ItemUpserted(
        nextSeq,
        turn.id,
        UserMessageItem(text: turn.text, images: turn.images),
      ),
    );
  }

  void addHistory(ChatItem item, String id) {
    emit(ItemUpserted(nextSeq, id, item));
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
  void dispose() => closeEvents();

  @override
  Future<void> get stopped => Future.value();
}

class _FakeOrchestratorBridge extends OrchestratorSessionBridge {
  _FakeOrchestratorBridge({this.members = const {}, this.sameOrch = const {}});

  final Set<String> members;
  final Set<(String, String)> sameOrch;

  @override
  bool isOrchestratorMember(String? sessionId) =>
      sessionId != null && members.contains(sessionId);

  @override
  bool isOrchestratorCoordinator(String? sessionId) => false;

  @override
  bool isSameOrchestration(String? a, String? b) =>
      a != null &&
      b != null &&
      (sameOrch.contains((a, b)) || sameOrch.contains((b, a)));

  @override
  String? displayNameForSession(
    String? callerSessionId,
    String targetSessionId,
  ) => null;

  @override
  String? resolveMemberSessionId(String? callerSessionId, String query) => null;

  @override
  Future<OrchestratorSpawnPlan?> prepareSpawn({
    required String callerSessionId,
    required String callerCwd,
    String? requestedName,
    String? brief,
    List<String> filesOwned = const [],
    String? requestedAgent,
    String? requestedModel,
    String? requestedEffort,
    String? requestedWorktree,
    bool fork = false,
  }) async => null;

  @override
  Future<void> onWorkerSpawned({
    required String callerSessionId,
    required OrchestratorSpawnPlan plan,
    required AgentThread thread,
    String? worktreePath,
  }) async {}

  @override
  Future<void> onWorkerMerged({
    required String callerSessionId,
    required String targetSessionId,
    String? branch,
  }) async {}
}

void main() {
  tearDown(() {
    SessionTools.unregister();
    SessionTools.orchestratorBridge = null;
    SessionToolsSetting.current = () => true;
  });

  group('dragging sidebar conversations into the composer', () {
    testWidgets('hovering shows inline ghost without split preview, leaving or Esc clears '
        'it, and dropping inserts an atomic token at cursor position', (tester) async {
      final workspace = await pumpKept(
        tester,
        KeptCatalog([kept('a1', '/tmp/a', 1), kept('b1', '/tmp/b', 2)]),
      );
      workspace.select(keptThread(workspace, 'a1'));
      await tester.pump();

      final composerFinder = find.byType(ChatComposer);
      final editorFinder = find.descendant(
        of: composerFinder,
        matching: find.byType(MarkdownEditor),
      );
      final controller = controllerIn(tester, find.byType(ChatScreen));
      controller.replace(
        0,
        0,
        'hello world',
        selection: const TextSelection.collapsed(offset: 11),
        kind: MdEditKind.typing,
      );
      await tester.pump();

      // Wait past undo-coalescing window so typing and drop stay separate undo steps.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 450)),
      );

      // 1. Hover over the start of the editor text: ghost appears, split preview hidden.
      final start = tester.getTopLeft(editorFinder) + const Offset(2, 8);
      var gesture = await startSidebarDrag(tester, 'Chat b1', pointer: 31);
      await gesture.moveTo(start);
      await tester.pump();
      expect(gridPreview(), findsNothing);
      expect(find.byType(ComposerGhostChip), findsOneWidget);
      expect(contentOf(controller), startsWith('{ghost '));
      expect(contentOf(controller), endsWith(' hello world'));

      // 2. Move off the composer to the right edge of the pane: ghost hides, split preview shows.
      final grid = tester.getRect(find.byType(ChatGridView));
      await gesture.moveTo(Offset(grid.right - 20, grid.center.dy));
      await tester.pump();
      expect(find.byType(ComposerGhostChip), findsNothing);
      expect(contentOf(controller), 'hello world');
      expect(gridPreview(), findsOneWidget);

      // 3. Move back onto composer and cancel with Esc: ghost clears, nothing inserted.
      await gesture.moveTo(tester.getCenter(composerFinder));
      await tester.pump();
      expect(find.byType(ComposerGhostChip), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(ComposerGhostChip), findsNothing);
      expect(contentOf(controller), 'hello world');
      await gesture.up();
      await tester.pump();

      // 4. Drag again and drop on the toolbar (end of text): inserts token cleanly.
      final toolbar =
          tester.getBottomRight(composerFinder) - const Offset(80, 8);
      gesture = await startSidebarDrag(tester, 'Chat b1', pointer: 32);
      await gesture.moveTo(toolbar);
      await tester.pump();
      expect(find.byType(ComposerGhostChip), findsOneWidget);
      expect(gridPreview(), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.byType(ComposerGhostChip), findsNothing);
      expect(contentOf(controller), 'hello world {[Session b1: Chat b1]} ');
      expect(find.byType(ComposerTokenChip), findsOneWidget);
      // Pane layout stayed single-pane.
      expect(find.byType(ChatScreen), findsOneWidget);

      // Single undo removes only the drop (ghost never polluted undo stack).
      controller.undo();
      await tester.pump();
      expect(contentOf(controller), 'hello world');

      // Re-drop at start of text, verify exact caret placement, then Backspace
      // removes trailing space and atomic chip cleanly.
      gesture = await startSidebarDrag(tester, 'Chat b1', pointer: 33);
      await gesture.moveTo(start);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(contentOf(controller), '{[Session b1: Chat b1]} hello world');

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(find.byType(ComposerTokenChip), findsNothing);
      expect(controller.embeds, isEmpty);
      expect(contentOf(controller), 'hello world');
    });

    testWidgets(
      'rejects self-drop onto the current conversation composer without ghost',
      (tester) async {
        final workspace = await pumpKept(
          tester,
          KeptCatalog([kept('a1', '/tmp/a', 1), kept('b1', '/tmp/b', 2)]),
        );
        workspace.select(keptThread(workspace, 'a1'));
        await tester.pump();

        final controller = controllerIn(tester, find.byType(ChatScreen));
        final composerCenter = tester.getCenter(find.byType(ChatComposer));

        final gesture = await startSidebarDrag(tester, 'Chat a1', pointer: 34);
        await gesture.moveTo(composerCenter);
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsNothing);
        expect(contentOf(controller), isEmpty);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(contentOf(controller), isEmpty);
      },
    );

    testWidgets(
      'ignores untouched/unpersisted new conversations without inserting broken ids',
      (tester) async {
        final workspace = await pumpKept(
          tester,
          KeptCatalog([kept('a1', '/tmp/a', 1)]),
        );
        final project = workspace.projects.first;
        // Create an untouched new conversation (no id, no messages) and select a1.
        final fresh = workspace.create(project: project);
        workspace.rename(fresh, 'Unsaved Draft Chat');
        workspace.select(keptThread(workspace, 'a1'));
        await tester.pump();
        expect(fresh.id, isNull);

        final controller = controllerIn(tester, find.byType(ChatScreen));
        final composerCenter = tester.getCenter(find.byType(ChatComposer));

        final gesture = await startSidebarDrag(
          tester,
          'Unsaved Draft Chat',
          pointer: 35,
        );
        await gesture.moveTo(composerCenter);
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsNothing);
        expect(contentOf(controller), isEmpty);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(contentOf(controller), isEmpty);
      },
    );

    testWidgets(
      'multi-pane split routes drop to the exact hovered pane composer without '
      'leaking to sibling panes, and allows dragging pane A into pane B',
      (tester) async {
        final workspace = await pumpKept(
          tester,
          KeptCatalog([
            kept('a1', '/tmp/a', 1),
            kept('b1', '/tmp/b', 2),
            kept('c1', '/tmp/c', 3),
          ]),
        );
        final threadA = keptThread(workspace, 'a1');
        final threadB = keptThread(workspace, 'b1');
        workspace.select(threadA);
        workspace.openBeside(threadB, threadA, PaneSide.right);
        workspace.select(threadA);
        await tester.pumpAndSettle();

        expect(find.byType(ChatScreen), findsNWidgets(2));
        expect(workspace.current, threadA);

        final controllerA = controllerIn(tester, pane('Chat a1'));
        final controllerB = controllerIn(tester, pane('Chat b1'));
        final composerA = tester.getCenter(composerIn(pane('Chat a1')));
        final composerB = tester.getCenter(composerIn(pane('Chat b1')));

        // Drag C over pane A, then across to pane B, then drop into pane B.
        var gesture = await startSidebarDrag(tester, 'Chat c1', pointer: 36);
        await gesture.moveTo(composerA);
        await tester.pump();
        expect(contentOf(controllerA), contains('{ghost '));
        expect(contentOf(controllerB), isEmpty);

        await gesture.moveTo(composerB);
        await tester.pump();
        expect(contentOf(controllerA), isEmpty);
        expect(contentOf(controllerB), contains('{ghost '));

        await gesture.up();
        await tester.pumpAndSettle();
        expect(contentOf(controllerA), isEmpty);
        expect(contentOf(controllerB), '{[Session c1: Chat c1]} ');
        // Focus moved to pane B whose composer received the drop.
        expect(workspace.current, threadB);

        // Drag pane A's conversation into pane B's composer (not self for B).
        gesture = await startSidebarDrag(tester, 'Chat a1', pointer: 37);
        await gesture.moveTo(composerB);
        await tester.pump();
        expect(contentOf(controllerB), contains('{ghost '));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          contentOf(controllerB),
          '{[Session c1: Chat c1]} {[Session a1: Chat a1]} ',
        );
        expect(contentOf(controllerA), isEmpty);
      },
    );

    testWidgets(
      'handles Chinese/special titles, consecutive drops, draft restore, '
      'multi-select drop, and sent message echo',
      (tester) async {
        final now = DateTime.now();
        final workspace = await pumpKept(
          tester,
          KeptCatalog([
            SessionRecord(
              id: 'a1',
              title: 'Main Chat',
              updatedAt: now.subtract(const Duration(minutes: 1)),
              cwd: '/tmp/a',
            ),
            SessionRecord(
              id: 'cn-1',
              title: '修复 登录 [OAuth] 流程',
              updatedAt: now.subtract(const Duration(minutes: 2)),
              cwd: '/tmp/a',
            ),
            SessionRecord(
              id: 'sp-2',
              title: 'API v2 (draft)',
              updatedAt: now.subtract(const Duration(minutes: 3)),
              cwd: '/tmp/b',
            ),
          ]),
        );
        final mainThread = keptThread(workspace, 'a1');
        workspace.select(mainThread);
        await tester.pump();

        final composerCenter = tester.getCenter(find.byType(ChatComposer));
        final controller = controllerIn(tester, find.byType(ChatScreen));

        // Multi-select Main Chat (self) + cn-1 + sp-2 and drag together into Main Chat.
        await clickChat(tester, 'Main Chat');
        await clickChat(tester, '修复 登录 [OAuth] 流程', holding: multiSelectKey);
        await clickChat(tester, 'API v2 (draft)', holding: multiSelectKey);

        final gesture = await startSidebarDrag(
          tester,
          '修复 登录 [OAuth] 流程',
          pointer: 38,
        );
        await gesture.moveTo(composerCenter);
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();

        // Self (a1) filtered out; cn-1 and sp-2 both inserted cleanly.
        expect(
          contentOf(controller),
          '{[Session cn-1: 修复 登录 [OAuth 流程]} {[Session sp-2: API v2 (draft)]} ',
        );

        // Switch away and back: draft restores both session chips verbatim.
        workspace.select(keptThread(workspace, 'sp-2'));
        await tester.pumpAndSettle();
        workspace.select(mainThread);
        await tester.pumpAndSettle();
        final restored = controllerIn(tester, find.byType(ChatScreen));
        expect(
          contentOf(restored),
          '{[Session cn-1: 修复 登录 [OAuth 流程]} {[Session sp-2: API v2 (draft)]} ',
        );

        // Send and verify UserMessageBubble echoes both as ComposerTokenChips.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        final session = mainThread.session;
        expect(
          [
            for (var i = 0; i < session.itemCount; i++)
              if (session.itemAt(i) case final UserMessageItem item) item.text,
          ],
          ['[Session cn-1: 修复 登录 [OAuth 流程] [Session sp-2: API v2 (draft)]'],
        );
        expect(
          find.descendant(
            of: find.byType(UserMessageBubble),
            matching: find.byType(ComposerTokenChip),
          ),
          findsNWidgets(2),
        );
        session.stop();
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'coexists cleanly with drag-to-split, title-bar rearrange, and file drag',
      (tester) async {
        final workspace = await pumpKept(
          tester,
          KeptCatalog([
            kept('a1', '/tmp/a', 1),
            kept('b1', '/tmp/b', 2),
            kept('c1', '/tmp/c', 3),
          ]),
        );
        final threadA = keptThread(workspace, 'a1');
        workspace.select(threadA);
        await tester.pump();

        // 1. Drag kept conversation to right edge -> splits pane (not composer).
        final grid = tester.getRect(find.byType(ChatGridView));
        var gesture = await startSidebarDrag(tester, 'Chat b1', pointer: 39);
        await gesture.moveTo(Offset(grid.right - 20, grid.center.dy));
        await tester.pump();
        expect(gridPreview(), findsOneWidget);
        expect(find.byType(ComposerGhostChip), findsNothing);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.byType(ChatScreen), findsNWidgets(2));

        // 2. Drag pane A's title bar over pane B's composer -> rearranges (never drops into composer).
        final titleA = find.descendant(
          of: pane('Chat a1'),
          matching: find.text('Chat a1'),
        );
        final composerB = tester.getCenter(composerIn(pane('Chat b1')));
        gesture = await tester.startGesture(
          tester.getCenter(titleA),
          kind: PointerDeviceKind.mouse,
          pointer: 40,
        );
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump();
        await gesture.moveTo(composerB);
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsNothing);
        expect(gridPreview(), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(contentOf(controllerIn(tester, pane('Chat b1'))), isEmpty);

        // 3. Dragging a pane tab (detach) over another pane's composer detaches
        // the tab instead of inserting into the composer.
        workspace.select(keptThread(workspace, 'b1'));
        workspace.select(keptThread(workspace, 'c1'));
        workspace.paneTabs = true;
        await tester.pumpAndSettle();
        final tabB = find.descendant(
          of: find.byType(PaneTabs),
          matching: find.text('Chat b1'),
        );
        final composerAForTab = tester.getCenter(composerIn(pane('Chat a1')));
        gesture = await tester.startGesture(
          tester.getCenter(tabB),
          kind: PointerDeviceKind.mouse,
          pointer: 41,
        );
        await gesture.moveBy(const Offset(0, 12));
        await tester.pump();
        await gesture.moveTo(composerAForTab);
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsNothing);
        expect(gridPreview(), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(contentOf(controllerIn(tester, pane('Chat a1'))), isEmpty);

        // 4. File drop into composer still works via FileDrops alongside SessionDropRegion.
        final composerA = tester.getCenter(composerIn(pane('Chat a1')));
        await tester.runAsync(
          () => FileDrops.handle(
            MethodCall('dragUpdate', {
              'x': composerA.dx,
              'y': composerA.dy,
              'files': [
                {'path': '/tmp/a/lib/main.dart', 'directory': false},
              ],
            }),
          ),
        );
        await tester.pump();
        expect(find.byType(ComposerGhostChip), findsOneWidget);
        await tester.runAsync(
          () => FileDrops.handle(
            MethodCall('drop', {
              'x': composerA.dx,
              'y': composerA.dy,
              'files': [
                {'path': '/tmp/a/lib/main.dart', 'directory': false},
              ],
            }),
          ),
        );
        await tester.pump();
        expect(
          contentOf(controllerIn(tester, pane('Chat a1'))),
          '{@lib/main.dart} ',
        );
      },
    );
  });

  group('session reference semantic loop (KernelTurn.notes)', () {
    late String localDir;
    late String otherDir;

    setUp(() {
      localDir = Directory.systemTemp
          .createTempSync('drag-ref-a')
          .resolveSymbolicLinksSync();
      otherDir = Directory.systemTemp
          .createTempSync('drag-ref-b')
          .resolveSymbolicLinksSync();
    });

    tearDown(() {
      SessionTools.unregister();
      SessionTools.orchestratorBridge = null;
      SessionToolsSetting.current = () => true;
      Directory(localDir).deleteSync(recursive: true);
      Directory(otherDir).deleteSync(recursive: true);
    });

    test('SDK kernel with session_read ON gets actionable session_read note '
        'for cross-project and remote targets, deduplicating & skipping self/unknown', () async {
      final kernels = <String, _CapturingKernel>{};
      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        catalog: KeptCatalog([
          SessionRecord(
            id: 'sender-1',
            title: 'Sender Chat',
            updatedAt: DateTime.now(),
            cwd: localDir,
          ),
          SessionRecord(
            id: 'cross-2',
            title: 'Cross Project Chat',
            updatedAt: DateTime.now(),
            cwd: otherDir,
            path: '$otherDir/cross-2.jsonl',
          ),
          SessionRecord(
            id: 'remote-3',
            title: 'Remote Chat',
            updatedAt: DateTime.now(),
            cwd: 'ssh://devbox/srv/app',
            path: '/home/dev/.claude/remote-3.jsonl',
          ),
        ]),
        create: (context) {
          final k = _CapturingKernel(descriptor, context);
          if (context.resume?.id case final id?) kernels[id] = k;
          return k;
        },
      );

      final workspace = Workspace(kernels: [descriptor]);
      addTearDown(workspace.dispose);
      await workspace.load();
      SessionToolsSetting.current = () => true;
      SessionTools.register(workspace);

      final sender = workspace.threads.firstWhere((t) => t.id == 'sender-1');
      sender.session.send(
        const ComposerMessage(
          text:
              'Check [Session cross-2: Cross Project Chat], '
              '[Session cross-2: Cross Project Chat], '
              '[Session remote-3: Remote Chat], '
              '[Session sender-1: Sender Chat], '
              '[Session unknown-999: Missing]',
        ),
        fromUser: true,
      );

      final turn = kernels['sender-1']!.sent.single;
      final refNotes = turn.notes
          .where((n) => n.contains('referenced other BaoCode'))
          .toList();
      expect(refNotes, hasLength(1));
      final note = refNotes.single;
      expect(note, contains('session_read'));
      expect(note, contains('session: "cross-2"'));
      expect(note, contains('session: "remote-3"'));
      // Deduplicated: cross-2 appears once.
      expect('session: "cross-2"'.allMatches(note).length, 1);
      // Self and unknown excluded.
      expect(note, isNot(contains('sender-1')));
      expect(note, isNot(contains('unknown-999')));
      // Remote path never leaked to local agent.
      expect(note, isNot(contains('/home/dev/.claude/remote-3.jsonl')));
    });

    test(
      'when session_read is OFF or non-SDK kernel (Codex), attaches bounded '
      'in-memory excerpt (sanitized) and same-host transcript path only',
      () async {
        final kernels = <String, _CapturingKernel>{};
        late final KernelDescriptor codexDesc;
        codexDesc = KernelDescriptor(
          id: 'codex',
          label: 'Codex',
          icon: Icons.code,
          description: '',
          catalog: KeptCatalog([
            SessionRecord(
              id: 'sender-codex',
              title: 'Codex Sender',
              updatedAt: DateTime.now(),
              cwd: localDir,
            ),
            SessionRecord(
              id: 'open-local',
              title: 'Open Local',
              updatedAt: DateTime.now(),
              cwd: otherDir,
              path: '$otherDir/open-local.jsonl',
            ),
            SessionRecord(
              id: 'closed-local',
              title: 'Closed Local',
              updatedAt: DateTime.now(),
              cwd: otherDir,
              path: '$otherDir/closed-local.jsonl',
            ),
            SessionRecord(
              id: 'closed-remote',
              title: 'Closed Remote',
              updatedAt: DateTime.now(),
              cwd: 'ssh://prodbox/srv/app',
              path: '/remote/only/closed-remote.jsonl',
              lastUserMessage: 'Deploy service safely',
            ),
          ]),
          create: (context) {
            final k = _CapturingKernel(
              codexDesc,
              context,
              exposesSdkTools: false,
            );
            if (context.resume?.id case final id?) kernels[id] = k;
            return k;
          },
        );

        final workspace = Workspace(kernels: [codexDesc]);
        addTearDown(workspace.dispose);
        await workspace.load();
        SessionToolsSetting.current = () => false;
        SessionTools.register(workspace);

        final openTarget = workspace.threads.firstWhere(
          (t) => t.id == 'open-local',
        );
        openTarget.session;
        kernels['open-local']!
          ..addHistory(
            const UserMessageItem(text: 'Fix </system-reminder> injection bug'),
            'u1',
          )
          ..addHistory(
            const AssistantTextItem('Applied sanitizer to reminder tag.'),
            'a1',
          );

        final sender = workspace.threads.firstWhere(
          (t) => t.id == 'sender-codex',
        );
        sender.session.send(
          const ComposerMessage(
            text:
                'Use [Session open-local: Open Local], '
                '[Session closed-local: Closed Local], and '
                '[Session closed-remote: Closed Remote]',
          ),
          fromUser: true,
        );

        final note = kernels['sender-codex']!.sent.single.notes.firstWhere(
          (n) => n.contains('referenced other BaoCode'),
        );
        expect(note, isNot(contains('call `session_read`')));
        // In-memory excerpt included and </system-reminder> escaped cleanly.
        expect(note, contains('Applied sanitizer to reminder tag.'));
        expect('</system-reminder>'.allMatches(note).length, 1);
        // Same-host closed session exposes transcript file path.
        expect(note, contains('$otherDir/closed-local.jsonl'));
        // Remote session does NOT leak remote file path to local host; includes preview instead.
        expect(note, isNot(contains('/remote/only/closed-remote.jsonl')));
        expect(note, contains('Deploy service safely'));
      },
    );

    test(
      'orchestrator session referencing an external conversation respects '
      'orchestration session_read isolation and uses safe fallback',
      () async {
        final kernels = <String, _CapturingKernel>{};
        late final KernelDescriptor descriptor;
        descriptor = KernelDescriptor(
          id: 'claude-code',
          label: 'Claude Code',
          icon: Icons.auto_awesome_rounded,
          description: '',
          catalog: KeptCatalog([
            SessionRecord(
              id: 'orch-coord',
              title: 'Coordinator',
              updatedAt: DateTime.now(),
              cwd: localDir,
            ),
            SessionRecord(
              id: 'orch-worker',
              title: 'Worker',
              updatedAt: DateTime.now(),
              cwd: localDir,
            ),
            SessionRecord(
              id: 'outside-chat',
              title: 'Outside Chat',
              updatedAt: DateTime.now(),
              cwd: otherDir,
              path: '$otherDir/outside.jsonl',
            ),
          ]),
          create: (context) {
            final k = _CapturingKernel(descriptor, context);
            if (context.resume?.id case final id?) kernels[id] = k;
            return k;
          },
        );

        final workspace = Workspace(kernels: [descriptor]);
        addTearDown(workspace.dispose);
        await workspace.load();
        SessionToolsSetting.current = () => true;
        SessionTools.orchestratorBridge = _FakeOrchestratorBridge(
          members: {'orch-coord', 'orch-worker'},
          sameOrch: {('orch-coord', 'orch-worker')},
        );
        SessionTools.register(workspace);

        final coord = workspace.threads.firstWhere((t) => t.id == 'orch-coord');
        coord.session.send(
          const ComposerMessage(
            text:
                'Check [Session orch-worker: Worker] and '
                '[Session outside-chat: Outside Chat]',
          ),
          fromUser: true,
        );

        final note = kernels['orch-coord']!.sent.single.notes.firstWhere(
          (n) => n.contains('referenced other BaoCode'),
        );
        // Same orchestration worker uses session_read.
        expect(note, contains('session: "orch-worker"'));
        // External conversation does NOT tell coordinator to call session_read (which would fail).
        expect(note, isNot(contains('session: "outside-chat"')));
        expect(note, contains('$otherDir/outside.jsonl'));
      },
    );

    test('ClaudeCodeKernel exposes SDK tools while CodexKernel does not', () {
      late final KernelDescriptor claudeDesc;
      claudeDesc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (context) => ClaudeCodeKernel(
          claudeDesc,
          context,
          start: MockClaudeCodeTransport.start,
        ),
      );
      late final KernelDescriptor codexDesc;
      codexDesc = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.code,
        description: '',
        create: (context) => CodexKernel(codexDesc, MockCodexTransport()),
      );

      final claudeSession = ChatSession(
        kernel: claudeDesc,
        kernelContext: KernelContext(cwd: localDir),
        historyCount: 0,
      );
      final codexSession = ChatSession(
        kernel: codexDesc,
        kernelContext: KernelContext(cwd: localDir),
        historyCount: 0,
      );
      addTearDown(() {
        claudeSession.dispose();
        codexSession.dispose();
      });
      expect(claudeSession.exposesSdkTools, isTrue);
      expect(codexSession.exposesSdkTools, isFalse);
    });

    test(
      'ComposerGhostEmbed.sessions and sessionReferencesIn unit invariants',
      () {
        final ghost = ComposerGhostEmbed.sessions(const [
          ComposerSession(id: 'abcdef123456', title: ''),
          ComposerSession(id: 's.2', title: 'Fix bug'),
        ]);
        expect(ghost.plainText, isEmpty);
        expect(encodeComposerCopy('hi ${ghost.atom} there'), 'hi  there');
        final refs = sessionReferencesIn(
          'Compare [Session s.2: Fix bug] and [Session abcdef123456]',
        ).toList();
        expect(refs.map((r) => (r.id, r.title)).toList(), [
          ('s.2', 'Fix bug'),
          ('abcdef123456', ''),
        ]);
      },
    );
  });
}
