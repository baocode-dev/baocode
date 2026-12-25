import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/orchestrator/orchestrator_host.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ChoiceSource implements KernelChoiceSource {
  _ChoiceSource({required this.options, String? initialId})
    : _selected = initialId ?? options.first.id;

  @override
  final List<KernelOption> options;

  String _selected;

  @override
  String? get selected => _selected;

  @override
  void select(String id) {
    final match = options.where((o) => o.id == id).firstOrNull;
    if (match != null) _selected = match.id;
  }
}

class _EffortSetting implements ModelSetting {
  _EffortSetting({String initial = 'medium'}) : _selected = initial;

  static const _options = [
    KernelOption('low', 'Low', Icons.speed, ''),
    KernelOption('medium', 'Medium', Icons.speed, ''),
    KernelOption('high', 'High', Icons.speed, ''),
    KernelOption('xhigh', 'XHigh', Icons.speed, ''),
  ];

  String _selected;

  @override
  List<KernelOption> optionsFor(String model) => _options;

  @override
  String? get selected => _selected;

  @override
  String? selectedFor(String model) => _selected;

  @override
  void select(String model, String id) {
    _selected = id;
  }

  @override
  bool get toggle => false;
}

class _FakeKernel
    implements AgentKernel, SelectsModel, SelectsEffort, ConfirmsModelSwitch {
  _FakeKernel(
    this.descriptor, {
    required this.sessionId,
    List<KernelOption>? modelOptions,
    String? initialModelId,
    String initialEffort = 'medium',
    this.restartingModels = const {},
  }) : model = _ChoiceSource(
         options:
             modelOptions ??
             const [
               KernelOption(
                 'claude-opus-4-6',
                 'Claude Opus 4.6',
                 Icons.bolt_rounded,
                 '',
                 group: KernelOptionGroup('claude-code', 'Claude Code'),
               ),
               KernelOption(
                 '@provider/gpt-6.3-astra',
                 'GPT 6.3 Astra (Relay)',
                 Icons.hub_outlined,
                 '',
                 group: KernelOptionGroup('provider', 'Custom Provider'),
               ),
               KernelOption(
                 '@plugin:codex/default',
                 'Codex Default',
                 Icons.terminal,
                 '',
                 group: KernelOptionGroup('plugin:codex', 'Codex'),
               ),
               KernelOption(
                 '@plugin:codex/gpt-6.3-astra',
                 'GPT 6.3 Astra',
                 Icons.terminal,
                 '',
                 group: KernelOptionGroup('plugin:codex', 'Codex'),
               ),
               KernelOption(
                 '@plugin:codex/gpt-5.4-codex',
                 'GPT 5.4 Codex',
                 Icons.terminal,
                 '',
                 group: KernelOptionGroup('plugin:codex', 'Codex'),
               ),
               KernelOption(
                 '@plugin:antigravity/gemini-4-neon',
                 'Gemini 4 Neon',
                 Icons.auto_awesome,
                 '',
                 group: KernelOptionGroup('plugin:antigravity', 'Antigravity'),
               ),
             ],
         initialId: initialModelId,
       ),
       effort = _EffortSetting(initial: initialEffort);

  @override
  final KernelDescriptor descriptor;

  @override
  final String? sessionId;

  @override
  final _ChoiceSource model;

  @override
  final _EffortSetting effort;

  final Set<String> restartingModels;

  final _events = StreamController<KernelEvent>.broadcast();
  final _stopped = Completer<void>();
  final List<KernelTurn> receivedTurns = [];
  final List<(String, InteractionAnswer)> answers = [];
  int cancelCalls = 0;
  int _seq = 0;

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  bool switchRestarts(String modelId) => restartingModels.contains(modelId);

  @override
  void send(KernelTurn turn) {
    receivedTurns.add(turn);
    _events.add(TurnStarted(++_seq, turn.id));
  }

  void finishLastTurn({String? reply}) {
    if (_events.isClosed || receivedTurns.isEmpty) return;
    final turnId = receivedTurns.last.id;
    if (reply != null) {
      _events.add(
        ItemUpserted(++_seq, 'reply-$_seq', AssistantTextItem(reply)),
      );
    }
    _events.add(TurnEnded(++_seq, turnId));
  }

  void emitToolCall(String path, {ToolKind kind = ToolKind.edit}) {
    _events.add(
      ItemUpserted(
        ++_seq,
        'tool-$_seq',
        ToolCallItem(kind: kind, target: path, path: path),
      ),
    );
  }

  void emitError(String text) {
    _events.add(
      ItemUpserted(++_seq, 'err-$_seq', NoticeItem(NoticeKind.error, text)),
    );
  }

  void emitInteraction(InteractionRequest request) {
    _events.add(InteractionRequested(++_seq, request));
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {
    answers.add((requestId, answer));
  }

  @override
  void cancel() {
    cancelCalls++;
    finishLastTurn();
  }

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release() {}

  @override
  void dispose() {
    if (!_stopped.isCompleted) _stopped.complete();
    unawaited(_events.close());
  }

  @override
  Future<void> get stopped => _stopped.future;
}

void main() {
  setUp(() {
    OrchestratorRuntimeRegistry.clear();
  });

  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  group('WorkspaceOrchestratorHost.resolveModelSelection', () {
    const options = [
      KernelOption(
        'claude-opus-4-6',
        'Claude Opus 4.6',
        Icons.bolt_rounded,
        '',
        group: KernelOptionGroup('claude-code', 'Claude Code'),
      ),
      KernelOption(
        '@provider/gpt-6.3-astra',
        'GPT 6.3 Astra',
        Icons.hub_outlined,
        '',
        group: KernelOptionGroup('provider', 'Relay'),
      ),
      KernelOption(
        '@plugin:codex/default',
        'Codex Default',
        Icons.terminal,
        '',
        group: KernelOptionGroup('plugin:codex', 'Codex'),
      ),
      KernelOption(
        '@plugin:codex/gpt-6.3-astra',
        'GPT 6.3 Astra',
        Icons.terminal,
        '',
        group: KernelOptionGroup('plugin:codex', 'Codex'),
      ),
      KernelOption(
        '@plugin:antigravity/gemini-4-neon',
        'Gemini 4 Neon',
        Icons.auto_awesome,
        '',
        group: KernelOptionGroup('plugin:antigravity', 'Antigravity'),
      ),
    ];

    test('matches @plugin:codex/<model> BEFORE @provider/<model> on name collision', () {
      final resolved = WorkspaceOrchestratorHost.resolveModelSelection(
        options,
        agentId: 'codex',
        modelId: 'gpt-6.3-astra',
        sessionKernelId: 'claude-code',
      );
      expect(resolved?.id, '@plugin:codex/gpt-6.3-astra');
    });

    test('matches @plugin:codex/default when codex modelId is omitted', () {
      final resolved = WorkspaceOrchestratorHost.resolveModelSelection(
        options,
        agentId: 'codex',
        modelId: null,
        sessionKernelId: 'claude-code',
      );
      expect(resolved?.id, '@plugin:codex/default');
    });

    test('claude-code target matches @provider/gpt-6.3-astra and ignores @plugin:codex', () {
      final resolved = WorkspaceOrchestratorHost.resolveModelSelection(
        options,
        agentId: 'claude-code',
        modelId: 'gpt-6.3-astra',
        sessionKernelId: 'claude-code',
      );
      expect(resolved?.id, '@provider/gpt-6.3-astra');
    });

    test('explicit @plugin:antigravity ref selects antigravity option', () {
      final resolved = WorkspaceOrchestratorHost.resolveModelSelection(
        options,
        agentId: 'claude-code',
        modelId: '@plugin:antigravity/gemini-4-neon',
        sessionKernelId: 'claude-code',
      );
      expect(resolved?.id, '@plugin:antigravity/gemini-4-neon');
    });
  });

  group('WorkspaceOrchestratorHost live integration', () {
    late List<_FakeKernel> spawnedKernels;
    late Workspace workspace;
    late AgentThread coordThread;
    late _FakeKernel coordKernel;
    late WorkspaceOrchestratorHost host;
    late OrchestratorRuntime runtime;

    void setupWorkspace({
      Duration stallDelay = const Duration(milliseconds: 40),
      String? coordInitialModel,
      String coordInitialEffort = 'high',
      Set<String> restartingModels = const {},
    }) {
      spawnedKernels = [];
      late KernelDescriptor claudeDesc;
      late KernelDescriptor codexDesc;
      var counter = 0;

      claudeDesc = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.bolt,
        description: '',
        create: (_) {
          final idx = ++counter;
          final k = _FakeKernel(
            claudeDesc,
            sessionId: idx == 1 ? 'coord-live' : 'worker-live-$idx',
            initialModelId: idx == 1 ? coordInitialModel : null,
            initialEffort: idx == 1 ? coordInitialEffort : 'medium',
            restartingModels: restartingModels,
          );
          spawnedKernels.add(k);
          return k;
        },
      );
      codexDesc = KernelDescriptor(
        id: 'codex',
        label: 'Codex',
        icon: Icons.terminal,
        description: '',
        create: (_) {
          final idx = ++counter;
          final k = _FakeKernel(
            codexDesc,
            sessionId: 'codex-worker-$idx',
            modelOptions: const [
              KernelOption('gpt-5.4-codex', 'GPT 5.4 Codex', Icons.terminal, ''),
              KernelOption('gpt-5.4-mini', 'GPT 5.4 Mini', Icons.terminal, ''),
            ],
          );
          spawnedKernels.add(k);
          return k;
        },
      );

      workspace = Workspace(kernels: [claudeDesc, codexDesc]);
      final project = workspace.projectAt('/repo');
      coordThread = workspace.startAgent(project, kernel: claudeDesc);
      // Touch session so kernel instantiates.
      coordThread.session;
      coordKernel = spawnedKernels.first;

      host = WorkspaceOrchestratorHost(
        workspace: workspace,
        coordinatorSessionId: 'coord-live',
        cwd: '/repo',
        stallDelay: stallDelay,
      );
      runtime = OrchestratorRuntime(
        host: host,
        boardStore: OrchestratorBoardStore(
          storage: MemoryOrchestratorBoardStorage(),
        ),
        sessionId: 'coord-live',
        cwd: '/repo',
      );
      runtime.enter();

      addTearDown(() {
        runtime.dispose();
        workspace.dispose();
      });
    }

    test('coordinatorDefaults unwraps @plugin:<id>/<model> and reads live effort', () {
      setupWorkspace(
        coordInitialModel: '@plugin:codex/gpt-6.3-astra',
        coordInitialEffort: 'xhigh',
      );
      // Select plugin model on coordinator session directly.
      coordThread.session.models!.onSelected(
        coordThread.session.models!.options.firstWhere(
          (o) => o.id == '@plugin:codex/gpt-6.3-astra',
        ),
      );
      final defaults = host.coordinatorDefaults()!;
      expect(defaults.agentId, 'codex');
      expect(defaults.modelId, 'gpt-6.3-astra');
      expect(defaults.effort, 'xhigh');
    });

    test('probeMember reads live streaming/steps/activity/error and auto-answers unattended prompts', () async {
      setupWorkspace();
      final project = workspace.projectAt('/repo');
      final wThread = workspace.startAgent(
        project,
        hideFromSidebar: true,
        parentSessionId: 'coord-live',
      );
      wThread.session;
      final wKernel = spawnedKernels.last;

      await runtime.recordSpawn(
        name: '后端',
        sessionId: wKernel.sessionId!,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Implement API',
      );
      host.attachWorkerThread('后端', wThread);

      // Idle initially -> waiting.
      expect(runtime.snapshot.memberByNameOrSession('后端')!.status, OrchestratorLiveStatus.waiting);

      // Start streaming + emit tool call -> working + stepsCount=1.
      wThread.session.send(const ComposerMessage(text: 'start'));
      wKernel.emitToolCall('lib/api.dart');
      await Future<void>.delayed(Duration.zero);

      final working = runtime.snapshot.memberByNameOrSession('后端')!;
      expect(working.status, OrchestratorLiveStatus.working);
      expect(working.stepsCount, 1);
      expect(working.currentActivity, 'edit: lib/api.dart');

      // Stray QuestionRequest in unattended worker is auto-skipped.
      wKernel.emitInteraction(
        const QuestionRequest(
          id: 'q-1',
          title: 'Confirm',
          questions: [
            Question(
              prompt: 'Continue?',
              options: [QuestionOption('Yes')],
            ),
          ],
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(wKernel.answers, hasLength(1));
      expect(wKernel.answers.first.$1, 'q-1');

      // Finish turn -> back to waiting.
      wKernel.finishLastTurn(reply: 'Done');
      await Future<void>.delayed(Duration.zero);
      expect(runtime.snapshot.memberByNameOrSession('后端')!.status, OrchestratorLiveStatus.waiting);
    });

    test('wakeMember wakes waiting target and never interrupts working target', () async {
      setupWorkspace();
      final project = workspace.projectAt('/repo');
      final wThread = workspace.startAgent(project, hideFromSidebar: true);
      wThread.session;
      final wKernel = spawnedKernels.last;

      await runtime.recordSpawn(
        name: '前端',
        sessionId: wKernel.sessionId!,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Build UI',
      );
      host.attachWorkerThread('前端', wThread);

      // Waiting -> immediately woken by @前端 post.
      await runtime.postMessage(from: '指挥官', text: '@前端 add tabs');
      await Future<void>.delayed(Duration.zero);
      expect(wKernel.receivedTurns, hasLength(1));
      expect(wKernel.receivedTurns.first.text, contains('add tabs'));
      expect(wThread.session.isStreaming, isTrue);

      // While streaming (working), another @前端 post MUST NOT interrupt it.
      await runtime.postMessage(from: '指挥官', text: '@前端 also add badges');
      await Future<void>.delayed(Duration.zero);
      expect(wKernel.cancelCalls, 0);
      expect(wKernel.receivedTurns, hasLength(1));

      // Once current turn finishes, deferred wake delivers cleanly.
      wKernel.finishLastTurn(reply: 'Added tabs');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(wKernel.receivedTurns, hasLength(2));
      expect(wKernel.receivedTurns.last.text, contains('also add badges'));
    });

    test('in-place model switch preserves session; cross-kernel switch and 429 trigger replacement handover', () async {
      setupWorkspace();
      final project = workspace.projectAt('/repo');
      final wThread = workspace.startAgent(project, hideFromSidebar: true);
      wThread.session;
      final wKernel = spawnedKernels.last;

      await runtime.recordSpawn(
        name: '后端',
        sessionId: wKernel.sessionId!,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Implement service',
      );
      host.attachWorkerThread('后端', wThread);

      // 1. Same-kernel in-place switch preserves exact session and thread.
      final inPlace = await runtime.switchMemberModel(
        nameOrSession: '后端',
        agent: 'claude-code',
        model: 'gpt-6.3-astra',
        effort: 'high',
      );
      expect(inPlace.sessionId, isNull);
      expect(wThread.session.models!.selected.id, '@provider/gpt-6.3-astra');
      expect(host.threadForMember('后端'), same(wThread));

      // 2. Cross-kernel switch (claude-code -> codex) stops old thread and
      //    spawns replacement keeping exact short name "后端" and #head ref.
      final cross = await runtime.switchMemberModel(
        nameOrSession: '后端',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        effort: 'xhigh',
      );
      expect(cross.sessionId, isNotNull);
      expect(cross.sessionId, isNot(wKernel.sessionId));
      final codexThread = host.threadForMember('后端')!;
      expect(codexThread, isNot(same(wThread)));
      expect(codexThread.title, '后端');
      expect(codexThread.session.kernel.id, 'codex');
      expect(codexThread.session.models!.selected.id, 'gpt-5.4-codex');
      expect(spawnedKernels.last.receivedTurns.single.text, contains('Board head is #'));

      // 3. 429 rate-limit handover spawns replacement on fallback upstream and
      //    increments fallbackCount while keeping short name "后端".
      final replacement = await host.handoverOnRateLimit(
        '后端',
        reason: '429 Too Many Requests',
      );
      expect(replacement, isNotNull);
      expect(replacement, isNot(same(codexThread)));
      expect(replacement!.title, '后端');
      final after = runtime.snapshot.memberByNameOrSession('后端')!;
      expect(after.fallbackCount, 1);
      expect(after.sessionId, isNot(cross.sessionId));
    });

    test('pauseMember/resumeMember and pauseCoordinator/resumeCoordinator work kernel-agnostically via stop() + send()', () async {
      setupWorkspace();
      final project = workspace.projectAt('/repo');
      final wThread = workspace.startAgent(project, hideFromSidebar: true);
      wThread.session;
      final wKernel = spawnedKernels.last;

      await runtime.recordSpawn(
        name: '后端',
        sessionId: wKernel.sessionId!,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Work',
      );
      host.attachWorkerThread('后端', wThread);

      wThread.session.send(const ComposerMessage(text: 'working'));
      await Future<void>.delayed(Duration.zero);
      expect(wThread.session.isStreaming, isTrue);

      // Pause worker stops streaming via cancel() without destroying thread.
      await runtime.pauseMember('后端', reason: 'pause check');
      await Future<void>.delayed(Duration.zero);
      expect(wKernel.cancelCalls, 1);
      expect(wThread.isOpen, isTrue);
      expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isTrue);

      // Resume worker sends steering message cleanly on the exact same session.
      final beforeTurns = wKernel.receivedTurns.length;
      await runtime.resumeMember('后端', text: 'skip docs and finish tests');
      await Future<void>.delayed(Duration.zero);
      expect(runtime.snapshot.memberByNameOrSession('后端')!.paused, isFalse);
      expect(wKernel.receivedTurns.length, beforeTurns + 1);
      expect(wKernel.receivedTurns.last.text, contains('skip docs and finish tests'));

      // Pause & resume main coordinator conversation kernel-agnostically too.
      coordThread.session.send(const ComposerMessage(text: 'coordinating'));
      await Future<void>.delayed(Duration.zero);
      expect(coordThread.session.isStreaming, isTrue);
      await runtime.pauseMember(orchestratorCoordinatorName);
      await Future<void>.delayed(Duration.zero);
      expect(coordKernel.cancelCalls, 1);
      expect(runtime.snapshot.coordinatorPaused, isTrue);

      final coordBefore = coordKernel.receivedTurns.length;
      await runtime.resumeMember(
        orchestratorCoordinatorName,
        text: 'continue wrap-up',
      );
      await Future<void>.delayed(Duration.zero);
      expect(runtime.snapshot.coordinatorPaused, isFalse);
      expect(coordKernel.receivedTurns.length, coordBefore + 1);
      expect(coordKernel.receivedTurns.last.text, contains('continue wrap-up'));
    });

    test('0-token Stall Watchdog detects idle deadlock, caps at 3 per head, and skips paused/closed boards', () async {
      setupWorkspace(stallDelay: const Duration(milliseconds: 25));
      final project = workspace.projectAt('/repo');
      final wThread = workspace.startAgent(project, hideFromSidebar: true);
      wThread.session;
      final wKernel = spawnedKernels.last;

      await runtime.recordSpawn(
        name: '后端',
        sessionId: wKernel.sessionId!,
        agent: 'claude-code',
        model: 'claude-opus-4-6',
        brief: 'Build feature',
      );
      host.attachWorkerThread('后端', wThread);

      // Both coordinator and worker are idle on an unclosed unfinished task.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(runtime.snapshot.stallAlert, isNotNull);
      expect(runtime.snapshot.stallAlert!.targetName, '后端');
      expect(coordKernel.receivedTurns, hasLength(1));
      expect(coordKernel.receivedTurns.first.text, contains('Stall Watchdog'));

      // Finish coordinator turn twice without new board posts -> hits cap of 3!
      coordKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(coordKernel.receivedTurns, hasLength(2));

      coordKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(coordKernel.receivedTurns, hasLength(3));

      // 4th idle settlement at the SAME head must NOT alert again!
      coordKernel.finishLastTurn();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(coordKernel.receivedTurns, hasLength(3));

      // Pausing all suppresses watchdog completely even on new head.
      await runtime.pauseAll();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(coordKernel.receivedTurns, hasLength(3));
    });
  });
}
