import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart';
import 'package:bao_link/blob.dart' hide bytesToHex, hexToBytes;
import 'package:bao_link/mesh.dart';
import 'package:bao_link/sync.dart' hide bytesToHex;
import 'package:bao_link/v3.dart';
import 'package:bao_proto/bao_proto.dart' as proto;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/link/chat_codec.dart';
import 'package:baocode/link/v3_workspace_service.dart';
import 'package:baocode/link/workspace_bridge.dart';
import 'package:baocode/orchestrator/orchestrator_board.dart' as orch;
import 'package:baocode/orchestrator/orchestrator_runtime.dart'
    show NoopOrchestratorHostDelegate, OrchestratorRuntime;
import 'package:baocode/workspace/workspace.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _decodeJson(Uint8List bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;

Uint8List _encodeJson(Map<String, Object?> map) =>
    Uint8List.fromList(utf8.encode(jsonEncode(map)));

List<CatalogOp> _catalogOpsSince(SyncHub hub, int seq) {
  final result = hub.catalog.syncSince(
    clientEpoch: hub.catalog.epoch,
    clientSeq: seq,
  );
  return [if (result is CatalogDeltaResult) ...result.delta.ops];
}

bool _hasBoardUpsertSince(SyncHub hub, int seq) => _catalogOpsSince(
  hub,
  seq,
).any((op) => op.kind == CatalogOpKind.boardUpsert);

Future<Map<String, Object?>> _rpcJson(
  V3Peer client,
  String method,
  Map<String, Object?> params,
) async {
  final res = await client.callRpc(method, _encodeJson(params));
  return _decodeJson(res.payload);
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<(LinkPeer, LinkPeer)> _connectedPeers() async {
  final (a, b) = MemoryLinkConnection.pair(
    a: LinkIdentity.generate().id,
    b: LinkIdentity.generate().id,
  );
  final accepted = LinkPeer.accept(b);
  final connected = await LinkPeer.connect(a);
  return (connected, await accepted);
}

class _FakeOrchHost extends NoopOrchestratorHostDelegate {
  final Map<String, orch.OrchestratorLiveProbe> memberProbes = {};
  final List<String> stoppedMembers = [];
  int stopAllCount = 0;
  final List<String?> resumedCoordinatorTexts = [];

  @override
  orch.OrchestratorLiveProbe probeMember(String name, String? sessionId) =>
      memberProbes[name] ?? orch.OrchestratorLiveProbe.empty;

  @override
  Future<void> stopMember(orch.OrchestratorMemberView member) async {
    stoppedMembers.add(member.name);
    memberProbes[member.name] = const orch.OrchestratorLiveProbe(
      isOpen: true,
      isStreaming: false,
      stepsCount: 3,
      currentActivity: '',
    );
  }

  @override
  void stopAllMembers() {
    stopAllCount++;
    for (final name in memberProbes.keys.toList()) {
      memberProbes[name] = const orch.OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: false,
      );
    }
  }

  @override
  Future<void> resumeCoordinator({String? text}) async {
    resumedCoordinatorTexts.add(text);
  }
}

class _ChoiceSource implements KernelChoiceSource {
  _ChoiceSource({
    required this.getOptions,
    required this.getSelected,
    required this.onSelect,
  });

  final List<KernelOption> Function() getOptions;
  final String? Function() getSelected;
  final void Function(String id) onSelect;

  @override
  List<KernelOption> get options => getOptions();

  @override
  String? get selected => getSelected();

  @override
  void select(String id) => onSelect(id);
}

class _EffortSetting implements ModelSetting {
  _EffortSetting({
    required this.options,
    required this.getSelected,
    required this.onSelect,
  });

  final List<KernelOption> options;
  final String? Function() getSelected;
  final void Function(String model, String id) onSelect;

  @override
  List<KernelOption> optionsFor(String model) => options;

  @override
  String? get selected => getSelected();

  @override
  String? selectedFor(String model) => getSelected();

  @override
  void select(String model, String id) => onSelect(model, id);

  @override
  bool get toggle => false;
}

class _SelectableKernel
    implements AgentKernel, SelectsMode, SelectsModel, SelectsEffort {
  _SelectableKernel(
    this.descriptor,
    this.context, {
    String initialMode = 'agent',
    String initialModel = 'claude-opus-4-6',
    String initialEffort = 'medium',
    this.deferModels = false,
  }) : _mode = initialMode,
       _model = context.settings[KernelChoiceKind.model.name] ?? initialModel,
       _effort =
           context.settings[KernelChoiceKind.effort.name] ?? initialEffort {
    if (context.settings[KernelChoiceKind.mode.name] case final m?
        when m != orch.orchestratorModeId) {
      _mode = m;
    }
  }

  @override
  final KernelDescriptor descriptor;

  final KernelContext context;
  final bool deferModels;
  bool _modelsLoaded = false;

  String _mode;
  String _model;
  String _effort;
  int _seq = 0;
  int stopCalls = 0;
  final _events = StreamController<KernelEvent>.broadcast();

  static const _modeOptions = [
    KernelOption('agent', 'Agent', Icons.auto_awesome_rounded, 'Agent mode'),
    KernelOption('ask', 'Ask', Icons.help_outline_rounded, 'Ask mode'),
    KernelOption('plan', 'Plan', Icons.list_alt_rounded, 'Plan mode'),
  ];

  static const _modelOptions = [
    KernelOption('claude-opus-4-6', 'Claude Opus 4.6', Icons.smart_toy, ''),
    KernelOption('claude-sonnet-4-6', 'Claude Sonnet 4.6', Icons.smart_toy, ''),
    KernelOption('gpt-5.4-codex', 'GPT-5.4 Codex', Icons.smart_toy, ''),
  ];

  static const _effortOptions = [
    KernelOption('low', 'Low', Icons.speed, ''),
    KernelOption('medium', 'Medium', Icons.speed, ''),
    KernelOption('high', 'High', Icons.speed, ''),
  ];

  void emitModelsReady() {
    _modelsLoaded = true;
    _events.add(KernelInfoChanged(++_seq));
  }

  @override
  Stream<KernelEvent> get events => _events.stream;

  @override
  KernelHealth get health => const KernelHealth(KernelHealthStatus.ready);

  @override
  String? get sessionId => context.resume?.id;

  @override
  KernelChoiceSource get mode => _ChoiceSource(
    getOptions: () => _modeOptions,
    getSelected: () => _mode,
    onSelect: (id) {
      _mode = id;
      _events.add(KernelInfoChanged(++_seq));
    },
  );

  @override
  KernelChoiceSource get model => _ChoiceSource(
    getOptions: () => deferModels && !_modelsLoaded ? const [] : _modelOptions,
    getSelected: () => _model,
    onSelect: (id) {
      _model = id;
      _events.add(KernelInfoChanged(++_seq));
    },
  );

  @override
  ModelSetting get effort => _EffortSetting(
    options: _effortOptions,
    getSelected: () => _effort,
    onSelect: (modelId, id) {
      _model = modelId;
      _effort = id;
      _events.add(KernelInfoChanged(++_seq));
    },
  );

  @override
  void send(KernelTurn turn) {}

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    stopCalls++;
  }

  @override
  void restart() {}

  @override
  void prepare() {}

  @override
  void release({bool force = false}) {}

  @override
  Future<void> get stopped => Future<void>.value();

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

void main() {
  group('ChatCodec orchestrator tool items', () {
    test(
      'round-trips board_post agentMsg and orchestrator_control orchCtrl',
      () {
        const post = ToolCallItem(
          kind: ToolKind.other,
          tool: 'board_post',
          target: '@worker-1',
          status: ToolStatus.succeeded,
          input: {
            'text': '@worker-1 please implement bridge',
            'to': 'worker-1',
          },
        );
        final encodedPost = ChatCodec.encode(post);
        expect(encodedPost['agentMsg'], {
          'text': '@worker-1 please implement bridge',
          'to': 'worker-1',
        });
        final decodedPost =
            ChatCodec.decode(jsonDecode(jsonEncode(encodedPost)))!
                as ToolCallItem;
        expect(decodedPost.input['text'], '@worker-1 please implement bridge');
        expect(decodedPost.input['to'], 'worker-1');

        const ctrl = ToolCallItem(
          kind: ToolKind.other,
          tool: 'orchestrator_control',
          target: 'model',
          status: ToolStatus.succeeded,
          input: {
            'action': 'model',
            'target': 'worker-1',
            'model': 'gpt-5.4-codex',
            'effort': 'high',
          },
        );
        final encodedCtrl = ChatCodec.encode(ctrl);
        expect(encodedCtrl['orchCtrl'], {
          'action': 'model',
          'target': 'worker-1',
          'model': 'gpt-5.4-codex',
          'effort': 'high',
        });
        final decodedCtrl =
            ChatCodec.decode(jsonDecode(jsonEncode(encodedCtrl)))!
                as ToolCallItem;
        expect(decodedCtrl.input['action'], 'model');
        expect(decodedCtrl.input['target'], 'worker-1');
        expect(decodedCtrl.input['model'], 'gpt-5.4-codex');
        expect(decodedCtrl.input['effort'], 'high');
      },
    );

    test(
      'preserves <agent-message> text and sender fields on UserMessageItem',
      () {
        const msg = UserMessageItem(
          text: '<agent-message from="worker-1">All done</agent-message>',
          fromAgent: 'worker-1',
          fromSession: 'w-1',
        );
        final encoded = ChatCodec.encode(msg, session: (id) => 'phone-$id');
        expect(encoded['text'], msg.text);
        expect(encoded['agent'], 'worker-1');
        expect(encoded['agentSession'], 'phone-w-1');
        final decoded =
            ChatCodec.decode(jsonDecode(jsonEncode(encoded)))!
                as UserMessageItem;
        expect(decoded.text, msg.text);
        expect(decoded.fromAgent, 'worker-1');
        expect(decoded.fromSession, 'phone-w-1');
      },
    );
  });

  group('WorkspaceBridge orchestrator mode, board sync & worker opening', () {
    late Workspace workspace;
    late WorkspaceBridge bridge;
    late LinkPeer phone;
    late List<_SelectableKernel> createdKernels;
    late _FakeOrchHost fakeHost;
    late String coordId;
    late AgentThread coordThread;
    final orchEvents = <Map<String, Object?>>[];
    final stateEvents = <LinkState>[];
    final sessionUpdates = <LinkSessionUpdate>[];
    bool deferWorkerModels = false;

    setUp(() async {
      createdKernels = [];
      orchEvents.clear();
      stateEvents.clear();
      sessionUpdates.clear();
      deferWorkerModels = false;
      fakeHost = _FakeOrchHost();
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) => fakeHost;

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.auto_awesome_rounded,
        description: '',
        create: (ctx) {
          final k = _SelectableKernel(
            descriptor,
            ctx,
            deferModels:
                deferWorkerModels && (ctx.resume?.id == 'cold-worker-async'),
          );
          createdKernels.add(k);
          return k;
        },
      );

      workspace = Workspace(
        projects: const [Project('demo', '/demo'), Project('app', '/app')],
        kernels: [descriptor],
      );
      workspace.agentSetup = (path) => path == '/app'
          ? AgentSetup(
              workspace: () => const KernelWorkspace(folders: ['/app']),
            )
          : null;

      coordThread = workspace.startAgent(workspace.projects.first);
      workspace.select(coordThread);
      coordThread.session.attach();
      await pumpEventQueue();
      coordId = WorkspaceBridge.idOf(coordThread);

      final LinkPeer desktop;
      (phone, desktop) = await _connectedPeers();

      bridge = WorkspaceBridge(
        workspace: workspace,
        peer: desktop,
        device: () =>
            const DeviceInfo(name: 'Mac', kind: 'mac', system: 'macOS'),
        throttle: const Duration(milliseconds: 20),
      )..start();

      final sub = phone.events.listen((event) {
        if (event.name == WorkspaceBridge.orchestratorEvent &&
            event.data is Map<String, Object?>) {
          orchEvents.add(event.data! as Map<String, Object?>);
        } else if (event.name == LinkEvents.state &&
            event.data is Map<String, Object?>) {
          stateEvents.add(
            LinkState.fromJson(event.data! as Map<String, Object?>),
          );
        } else if (event.name == LinkEvents.session &&
            event.data is Map<String, Object?>) {
          sessionUpdates.add(
            LinkSessionUpdate.fromJson(event.data! as Map<String, Object?>),
          );
        }
      });
      addTearDown(sub.cancel);
    });

    tearDown(() async {
      OrchestratorRuntime.defaultHostBuilder = null;
      bridge.dispose();
      await phone.close();
      workspace.dispose();
    });

    test(
      'switches into and out of orchestrator mode and syncs state + choices',
      () async {
        final openJson =
            (await bridge.handle(LinkMethods.open, {'session': coordId}))!
                as Map<String, Object?>;
        final opened = LinkSessionUpdate.fromJson(openJson);
        final modeChoice = opened.choices.firstWhere((c) => c.kind == 'mode');
        expect(modeChoice.selected, 'agent');
        expect(
          modeChoice.options.map((o) => o.id),
          containsAll(['agent', 'ask', 'plan', 'orchestrator']),
        );
        final swarmOption = modeChoice.options.firstWhere(
          (o) => o.id == 'orchestrator',
        );
        expect(swarmOption.label, 'Swarm');

        // Enter orchestrator mode from mobile.
        await bridge.handle(LinkMethods.choose, {
          'session': coordId,
          'kind': 'mode',
          'option': 'orchestrator',
        });
        expect(coordThread.session.isOrchestratorMode, isTrue);
        expect(coordThread.session.activeModeId, orch.orchestratorModeId);

        // State RPC immediately reports normalized `'orchestrator'` mode.
        final stateJson =
            (await bridge.handle(LinkMethods.state, const {}))!
                as Map<String, Object?>;
        final linkState = LinkState.fromJson(stateJson);
        final summary = linkState.sessions.firstWhere((s) => s.id == coordId);
        expect(summary.mode, 'orchestrator');

        // Session update and orchestrator board push arrive automatically.
        await _waitUntil(
          () =>
              sessionUpdates.any(
                (u) => u.choices.any(
                  (c) => c.kind == 'mode' && c.selected == 'orchestrator',
                ),
              ) &&
              orchEvents.any((e) => e['isEnabled'] == true),
        );

        // Exit orchestrator mode to `'plan'`.
        await bridge.handle(LinkMethods.choose, {
          'session': coordId,
          'kind': 'mode',
          'option': 'plan',
        });
        expect(coordThread.session.isOrchestratorMode, isFalse);
        expect(coordThread.session.activeModeId, 'plan');

        final afterExitState = LinkState.fromJson(
          (await bridge.handle(LinkMethods.state, const {}))!
              as Map<String, Object?>,
        );
        expect(
          afterExitState.sessions.firstWhere((s) => s.id == coordId).mode,
          'plan',
        );
        await _waitUntil(() => orchEvents.any((e) => e['isEnabled'] == false));
      },
    );

    test(
      'blocks orchestrator mode on app-folder and hidden worker sessions',
      () async {
        final appThread = workspace.startAgent(workspace.projects[1]);
        appThread.session.attach();
        await pumpEventQueue();
        final appId = WorkspaceBridge.idOf(appThread);

        final appOpen = LinkSessionUpdate.fromJson(
          (await bridge.handle(LinkMethods.open, {'session': appId}))!
              as Map<String, Object?>,
        );
        final appModes = appOpen.choices.firstWhere((c) => c.kind == 'mode');
        expect(
          appModes.options.map((o) => o.id),
          isNot(contains('orchestrator')),
        );

        await expectLater(
          () => bridge.handle(LinkMethods.choose, {
            'session': appId,
            'kind': 'mode',
            'option': 'orchestrator',
          }),
          throwsA(
            isA<LinkRemoteException>().having(
              (e) => e.code,
              'code',
              LinkErrors.unsupported,
            ),
          ),
        );

        // Hidden worker thread must also exclude orchestrator mode.
        final workerThread = workspace.ensureOrchestratorWorkerThread(
          workspace.projects.first,
          sessionId: 'worker-hidden-1',
          title: 'backend',
          parentSessionId: coordId,
          hideFromSidebar: true,
        )!;
        workerThread.session.attach();
        await pumpEventQueue();
        final workerId = WorkspaceBridge.idOf(workerThread);

        final workerOpen = LinkSessionUpdate.fromJson(
          (await bridge.handle(LinkMethods.open, {'session': workerId}))!
              as Map<String, Object?>,
        );
        final workerModes = workerOpen.choices.firstWhere(
          (c) => c.kind == 'mode',
        );
        expect(
          workerModes.options.map((o) => o.id),
          isNot(contains('orchestrator')),
        );

        await expectLater(
          () => bridge.handle(LinkMethods.choose, {
            'session': workerId,
            'kind': 'mode',
            'option': 'orchestrator',
          }),
          throwsA(
            isA<LinkRemoteException>().having(
              (e) => e.code,
              'code',
              LinkErrors.unsupported,
            ),
          ),
        );
      },
    );

    test('pushes full orchestrator board snapshot, live activity ticks, and handles stop/retry/snapshot RPCs', () async {
      await bridge.handle(LinkMethods.open, {'session': coordId});
      coordThread.session.enterOrchestratorMode();
      final runtime = coordThread.session.orchestrator;
      await runtime.setTitle('Mobile Orch Upgrade');
      await runtime.recordSpawn(
        name: 'backend',
        sessionId: 'worker-s-1',
        agent: 'codex',
        model: 'gpt-5.4-codex',
        effort: 'high',
        brief: 'Build bridge',
        filesOwned: const ['lib/link/workspace_bridge.dart'],
      );
      fakeHost.memberProbes['backend'] = const orch.OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: true,
        stepsCount: 5,
        currentActivity: 'Editing workspace_bridge.dart',
      );
      await runtime.postMessageWithDelivery(
        from: 'backend',
        text: '@指挥官 [done] bridge ready',
      );
      runtime.setCoordinatorBlock(
        orch.OrchestratorCoordinatorBlock(
          kind: orch.OrchestratorCoordinatorBlockKind.quota,
          reason: '429 quota exceeded',
          resetsAt: DateTime.utc(2026, 12, 30, 12, 0),
          modelId: 'claude-opus-4-6',
          detectedAt: DateTime.utc(2026, 12, 30, 11, 0),
        ),
      );
      runtime.recordStallAlert(
        orch.OrchestratorStallAlert(
          seq: runtime.snapshot.head,
          reason: 'Team idle with open task',
          targetName: 'backend',
          createdAt: DateTime.utc(2026, 12, 30, 11, 5),
        ),
      );

      await _waitUntil(
        () => orchEvents.any(
          (e) =>
              e['title'] == 'Mobile Orch Upgrade' &&
              e['coordinatorBlock'] != null &&
              e['stallAlert'] != null,
        ),
      );
      final snap = orchEvents.last;
      expect(snap['isEnabled'], isTrue);
      expect(snap['sessionId'], coordId);
      final members = (snap['members'] as List).cast<Map<String, Object?>>();
      expect(members, hasLength(1));
      final m = members.single;
      expect(m['name'], 'backend');
      expect(m['sessionId'], 'worker-s-1');
      expect(m['agent'], 'codex');
      expect(m['model'], 'gpt-5.4-codex');
      expect(m['effort'], 'high');
      expect(m['status'], 'working');
      expect(m['currentActivity'], 'Editing workspace_bridge.dart');
      expect(m['stepsCount'], 5);
      expect(m['postsCount'], 1);
      expect(m['taskDone'], isTrue);
      expect(m['merged'], isFalse);
      expect(m['adopted'], isFalse);

      final messages = (snap['messages'] as List).cast<Map<String, Object?>>();
      expect(messages.any((msg) => msg['from'] == 'backend'), isTrue);
      final postMsg = messages.firstWhere((msg) => msg['from'] == 'backend');
      expect(postMsg['mentions'], contains(orch.orchestratorCoordinatorName));
      expect(postMsg['text'], '@指挥官 [done] bridge ready');
      expect(postMsg['ts'], isA<int>());

      final block = snap['coordinatorBlock'] as Map<String, Object?>;
      expect(block['kind'], 'quota');
      expect(block['reason'], '429 quota exceeded');
      final alert = snap['stallAlert'] as Map<String, Object?>;
      expect(alert['targetName'], 'backend');

      // Non-structural live activity tick still triggers real-time push!
      fakeHost.memberProbes['backend'] = const orch.OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: true,
        stepsCount: 9,
        currentActivity: 'Running dart analyze',
      );
      runtime.notifyLiveChanged(structural: false);
      await _waitUntil(
        () => orchEvents.any((e) {
          final list = (e['members'] as List?)?.cast<Map<String, Object?>>();
          return list != null &&
              list.isNotEmpty &&
              list.first['currentActivity'] == 'Running dart analyze' &&
              list.first['stepsCount'] == 9;
        }),
      );

      // Snapshot refresh RPC.
      final snapReply =
          (await bridge.handle(WorkspaceBridge.orchestratorSnapshotMethod, {
                'session': coordId,
              }))!
              as Map<String, Object?>;
      expect(snapReply['found'], isTrue);
      expect((snapReply['snapshot'] as Map)['title'], 'Mobile Orch Upgrade');

      // Stop single member RPC.
      final stopReply =
          (await bridge.handle(WorkspaceBridge.orchestratorStopMemberMethod, {
                'session': coordId,
                'member': 'backend',
              }))!
              as Map<String, Object?>;
      expect(stopReply['ok'], isTrue);
      expect(fakeHost.stoppedMembers, ['backend']);

      // Idle coordinator + running member stop via LinkMethods.stop.
      fakeHost.memberProbes['backend'] = const orch.OrchestratorLiveProbe(
        isOpen: true,
        isStreaming: true,
      );
      runtime.notifyLiveChanged(structural: true);
      await bridge.handle(LinkMethods.stop, {'session': coordId});
      expect(fakeHost.stopAllCount, 1);

      // Retry blocked coordinator RPC clears block & stall alert and resumes.
      final retryReply =
          (await bridge.handle(
                WorkspaceBridge.orchestratorRetryCoordinatorMethod,
                {'session': coordId, 'text': 'Continue after switching model'},
              ))!
              as Map<String, Object?>;
      expect(retryReply['ok'], isTrue);
      expect(fakeHost.resumedCoordinatorTexts, [
        'Continue after switching model',
      ]);
      final afterRetrySnap = retryReply['snapshot'] as Map<String, Object?>;
      expect(afterRetrySnap['coordinatorBlock'], isNull);
      expect(afterRetrySnap['stallAlert'], isNull);
    });

    test('filters hidden workers from state list and cold-restores worker with model/effort on open', () async {
      coordThread.session.enterOrchestratorMode();
      final runtime = coordThread.session.orchestrator;
      await runtime.recordSpawn(
        name: 'cold-worker',
        sessionId: 'cold-worker-1',
        agent: 'claude-code',
        model: 'claude-sonnet-4-6',
        effort: 'high',
        brief: 'Cold restored member',
      );

      // Before opening: cold worker is NOT in workspace.threads and NOT in state.
      final stateBefore = LinkState.fromJson(
        (await bridge.handle(LinkMethods.state, const {}))!
            as Map<String, Object?>,
      );
      expect(
        stateBefore.sessions.map((s) => s.id),
        isNot(contains('cold-worker-1')),
      );

      // Open cold-restored worker by sessionId from mobile!
      final opened = LinkSessionUpdate.fromJson(
        (await bridge.handle(LinkMethods.open, {'session': 'cold-worker-1'}))!
            as Map<String, Object?>,
      );
      expect(opened.session, 'cold-worker-1');
      final modelChoice = opened.choices.firstWhere((c) => c.kind == 'model');
      final effortChoice = opened.choices.firstWhere((c) => c.kind == 'effort');
      expect(modelChoice.selected, 'claude-sonnet-4-6');
      expect(effortChoice.selected, 'high');
      // Worker must NOT expose orchestrator mode.
      final modeChoice = opened.choices.firstWhere((c) => c.kind == 'mode');
      expect(
        modeChoice.options.map((o) => o.id),
        isNot(contains('orchestrator')),
      );
      // Parent linkage is preserved on workspace.
      expect(
        workspace.orchestratorParentSessionIdOf('cold-worker-1'),
        isNotEmpty,
      );

      // After opening: hidden worker is STILL filtered out of mobile state list!
      final stateAfter = LinkState.fromJson(
        (await bridge.handle(LinkMethods.state, const {}))!
            as Map<String, Object?>,
      );
      expect(
        stateAfter.sessions.map((s) => s.id),
        isNot(contains('cold-worker-1')),
      );

      // Async plugin model options loading after open still syncs worker model/effort.
      deferWorkerModels = true;
      await runtime.recordSpawn(
        name: 'async-worker',
        sessionId: 'cold-worker-async',
        agent: 'claude-code',
        model: 'gpt-5.4-codex',
        effort: 'low',
        brief: 'Async model sync',
      );
      await bridge.handle(LinkMethods.open, {'session': 'cold-worker-async'});
      final asyncKernel = createdKernels.last;
      asyncKernel.emitModelsReady();
      await _waitUntil(
        () => sessionUpdates.any(
          (u) =>
              u.session == 'cold-worker-async' &&
              u.choices.any(
                (c) => c.kind == 'model' && c.selected == 'gpt-5.4-codex',
              ) &&
              u.choices.any((c) => c.kind == 'effort' && c.selected == 'low'),
        ),
      );
    });

    test(
      'Issue #1941: cold-restoring cross-project and cross-SSH workers from '
      'mobile preserves target projectPath and cwd instead of coordinator cwd',
      () async {
        coordThread.session.enterOrchestratorMode();
        final runtime = coordThread.session.orchestrator;
        await runtime.recordSpawn(
          name: 'cross-local',
          sessionId: 'cold-cross-local-1',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          effort: 'high',
          projectPath: '/app',
          brief: 'Cross-local worker',
        );
        await runtime.recordSpawn(
          name: 'cross-ssh',
          sessionId: 'cold-cross-ssh-1',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          effort: 'medium',
          projectPath: 'ssh://user@remote/srv/repo',
          brief: 'Cross-SSH worker',
        );
        await runtime.recordSpawn(
          name: 'cross-ssh-wt',
          sessionId: 'cold-cross-ssh-wt-1',
          agent: 'claude-code',
          model: 'claude-sonnet-4-6',
          effort: 'low',
          projectPath: 'ssh://user@remote/srv/repo',
          worktreeBranch: 'feat/remote',
          worktreePath: '/srv/repo-wt',
          brief: 'Cross-SSH worktree worker',
        );

        // 1. Open cold cross-local worker -> cwd & project.path must be /app (not /demo).
        await bridge.handle(LinkMethods.open, {
          'session': 'cold-cross-local-1',
        });
        final localKernel = createdKernels.last;
        expect(localKernel.context.cwd, '/app');
        expect(localKernel.context.resume?.cwd, '/app');
        final localThread = workspace.threads.firstWhere(
          (t) => t.id == 'cold-cross-local-1',
        );
        expect(localThread.project.path, '/app');

        // 2. Open cold cross-SSH worker -> cwd & project.path must be ssh://user@remote/srv/repo.
        await bridge.handle(LinkMethods.open, {'session': 'cold-cross-ssh-1'});
        final sshKernel = createdKernels.last;
        expect(sshKernel.context.cwd, 'ssh://user@remote/srv/repo');
        expect(sshKernel.context.resume?.cwd, 'ssh://user@remote/srv/repo');
        final sshThread = workspace.threads.firstWhere(
          (t) => t.id == 'cold-cross-ssh-1',
        );
        expect(sshThread.project.path, 'ssh://user@remote/srv/repo');
        expect(sshThread.project.host, 'user@remote');

        // 3. Open cold cross-SSH worker with bare remote worktree -> cwd qualified with SSH host.
        await bridge.handle(LinkMethods.open, {
          'session': 'cold-cross-ssh-wt-1',
        });
        final sshWtKernel = createdKernels.last;
        expect(sshWtKernel.context.cwd, 'ssh://user@remote/srv/repo-wt');
        expect(
          sshWtKernel.context.resume?.cwd,
          'ssh://user@remote/srv/repo-wt',
        );
        final sshWtThread = workspace.threads.firstWhere(
          (t) => t.id == 'cold-cross-ssh-wt-1',
        );
        expect(sshWtThread.project.path, 'ssh://user@remote/srv/repo');
      },
    );
  });

  group('V3WorkspaceService orchestrator board sync & control RPCs', () {
    late Directory tempDir;
    late Workspace workspace;
    late V3BlobScopeAuthorizer blobAuthorizer;
    late CasBlobStore blobStore;
    late SyncHub syncHub;
    late MeshPolicyStore policyStore;
    late AuthGuard authGuard;
    late V3WorkspaceService service;
    late _FakeOrchHost fakeHost;
    late AgentThread coordThread;
    late String coordId;

    String devId(String ch) => ch * 64;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('baocode_v3_orch_');
      fakeHost = _FakeOrchHost();
      OrchestratorRuntime.defaultHostBuilder = ({sessionId, cwd}) => fakeHost;

      late final KernelDescriptor descriptor;
      descriptor = KernelDescriptor(
        id: 'claude-code',
        label: 'Claude Code',
        icon: Icons.smart_toy_outlined,
        description: '',
        create: (ctx) => _SelectableKernel(descriptor, ctx),
      );
      workspace = Workspace(
        projects: const [Project('demo', '/demo')],
        kernels: [descriptor],
      );
      coordThread = workspace.startAgent(workspace.projects.first);
      workspace.select(coordThread);
      coordThread.session.attach();
      await pumpEventQueue();
      coordId = WorkspaceBridge.idOf(coordThread);

      blobAuthorizer = V3BlobScopeAuthorizer();
      blobStore = CasBlobStore(
        rootDir: Directory('${tempDir.path}/cas'),
        authorizer: blobAuthorizer,
        poolQuotas: const {
          BlobPool.avatarsIcons: 10 * 1024 * 1024,
          BlobPool.chatMedia: 20 * 1024 * 1024,
        },
      );
      await blobStore.init();
      syncHub = SyncHub();
      policyStore = MeshPolicyStore();
      authGuard = AuthGuard(store: policyStore);
      service = V3WorkspaceService(
        workspace: workspace,
        syncHub: syncHub,
        blobStore: blobStore,
        blobAuthorizer: blobAuthorizer,
        throttle: const Duration(milliseconds: 20),
      )..start();
    });

    tearDown(() async {
      OrchestratorRuntime.defaultHostBuilder = null;
      await service.dispose();
      await blobStore.close();
      workspace.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('projects activeModeId, retires catalog boards, board_delta, sync.board_snapshot & enforces scoped auth', () async {
      final peerId = devId('a');
      final scopedPeerId = devId('b');
      policyStore.grant(peerId, CapabilityGrant(scope: MeshScope.sessionRead));
      policyStore.grant(
        peerId,
        CapabilityGrant(scope: MeshScope.sessionInteract),
      );
      policyStore.grant(
        scopedPeerId,
        CapabilityGrant(scope: MeshScope.sessionRead),
      );
      policyStore.grant(
        scopedPeerId,
        CapabilityGrant(scope: MeshScope.sessionInteract),
      );

      final (serverConn, clientConn) = MemoryV3Connection.pair();
      final serverPeer = service.createPeer(
        peerId,
        serverConn,
        authGuard: authGuard,
      );
      final pushes = <V3PushMessage>[];
      final clientPeer = V3Peer(connection: clientConn, onPush: pushes.add);

      final (scopedServerConn, scopedClientConn) = MemoryV3Connection.pair();
      final scopedServerPeer = service.createPeer(
        scopedPeerId,
        scopedServerConn,
        authGuard: authGuard,
        allowedSessions: const {'other-session'},
      );
      final scopedClientPeer = V3Peer(connection: scopedClientConn);

      try {
        // Enter orchestrator mode and spawn a hidden worker.
        coordThread.session.enterOrchestratorMode();
        final runtime = coordThread.session.orchestrator;
        await runtime.setTitle('V3 Live Board');
        await runtime.recordSpawn(
          name: 'worker-v3',
          sessionId: 'v3-worker-1',
          agent: 'antigravity',
          model: 'gemini-3-pro',
          effort: 'high',
          brief: 'Test v3 board sync',
        );
        fakeHost.memberProbes['worker-v3'] = const orch.OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: true,
          stepsCount: 4,
          currentActivity: 'Analyzing protocol',
        );
        workspace.ensureOrchestratorWorkerThread(
          workspace.projects.first,
          sessionId: 'v3-worker-1',
          title: 'worker-v3',
          parentSessionId: coordId,
          hideFromSidebar: true,
        );

        await service.projectCatalog();

        // Catalog projects normalized `'orchestrator'` mode & excludes hidden worker.
        expect(syncHub.catalog.sessions[coordId]?.modeId, 'orchestrator');
        expect(syncHub.catalog.sessions.containsKey('v3-worker-1'), isFalse);
        // Boards are never projected to remote catalogs: a live orchestrator
        // session must not surface one to peers.
        expect(syncHub.catalog.boards, isEmpty);

        // A board left behind by an older build is retired via boardRemove.
        final beforeSeq = syncHub.catalog.catalogSeq;
        syncHub.catalog.upsertBoard(
          const CatalogBoardSummary(boardKey: 'legacy-board', title: 'Legacy'),
        );
        await service.projectCatalog();
        expect(syncHub.catalog.boards.containsKey('legacy-board'), isFalse);
        final result = syncHub.catalog.syncSince(
          clientEpoch: syncHub.catalog.epoch,
          clientSeq: beforeSeq,
        );
        expect(
          [if (result is CatalogDeltaResult) ...result.delta.ops].where(
            (op) =>
                op.kind == CatalogOpKind.boardRemove &&
                op.removeId == 'legacy-board',
          ),
          isNotEmpty,
        );

        // Subscribe via orchestrator.subscribe returns BoardDelta + full snapshot.
        final catalogSeqBeforeSubscribe = syncHub.catalog.catalogSeq;
        final subResp = await _rpcJson(clientPeer, 'orchestrator.subscribe', {
          'boardKey': coordId,
          'sinceSeq': 0,
        });
        expect(subResp['kind'], 'board_delta');
        expect((subResp['events'] as List).length, greaterThanOrEqualTo(2));
        final subSnap = subResp['snapshot'] as Map<String, Object?>;
        expect(subSnap['title'], 'V3 Live Board');
        expect(subSnap['isEnabled'], isTrue);
        final subMembers = (subSnap['members'] as List)
            .cast<Map<String, Object?>>();
        expect(subMembers.single['name'], 'worker-v3');
        expect(subMembers.single['effort'], 'high');
        expect(subMembers.single['currentActivity'], 'Analyzing protocol');
        // Replaying watched history on subscribe must not write board events
        // back into the catalog or emit boardUpsert catalog ops.
        expect(syncHub.catalog.boards, isEmpty);
        expect(
          _hasBoardUpsertSince(syncHub, catalogSeqBeforeSubscribe),
          isFalse,
        );

        // Live activity tick fans out sync.board_snapshot push to active peer.
        pushes.clear();
        fakeHost.memberProbes['worker-v3'] = const orch.OrchestratorLiveProbe(
          isOpen: true,
          isStreaming: true,
          stepsCount: 8,
          currentActivity: 'Writing tests',
        );
        runtime.notifyLiveChanged(structural: false);
        await _waitUntil(
          () => pushes.any((p) {
            if (p.method != 'sync.board_snapshot') return false;
            final map = _decodeJson(p.payload);
            final list = (map['members'] as List?)
                ?.cast<Map<String, Object?>>();
            return list != null &&
                list.isNotEmpty &&
                list.first['currentActivity'] == 'Writing tests';
          }),
        );

        // A live board event after subscribing keeps board state off the
        // catalog and produces no boardUpsert op or push.
        final catalogSeqBeforeLiveEvent = syncHub.catalog.catalogSeq;
        pushes.clear();
        await runtime.postMessage(from: 'worker-v3', text: 'Live board event');
        await _waitUntil(
          () => pushes.any((p) {
            if (p.method != 'sync.board') return false;
            final text = utf8.decode(p.payload);
            return text.contains('board_delta') &&
                text.contains('Live board event');
          }),
        );
        expect(syncHub.catalog.boards, isEmpty);
        expect(
          _hasBoardUpsertSince(syncHub, catalogSeqBeforeLiveEvent),
          isFalse,
        );
        expect(
          pushes.where((p) => utf8.decode(p.payload).contains('boardUpsert')),
          isEmpty,
        );

        // Stop member + retry coordinator RPCs work over v3.
        final stopResp = await _rpcJson(
          clientPeer,
          WorkspaceBridge.orchestratorStopMemberMethod,
          {'session': coordId, 'member': 'worker-v3'},
        );
        expect(stopResp['ok'], isTrue);
        expect(fakeHost.stoppedMembers, ['worker-v3']);

        runtime.setCoordinatorBlock(
          orch.OrchestratorCoordinatorBlock(
            kind: orch.OrchestratorCoordinatorBlockKind.auth,
            reason: 'Login expired',
            detectedAt: DateTime.utc(2026, 12, 30, 12, 0),
          ),
        );
        final retryResp = await _rpcJson(
          clientPeer,
          WorkspaceBridge.orchestratorRetryCoordinatorMethod,
          {'session': coordId},
        );
        expect(retryResp['ok'], isTrue);
        expect((retryResp['snapshot'] as Map)['coordinatorBlock'], isNull);
        expect(fakeHost.resumedCoordinatorTexts, [null]);

        // Scoped peer lacking coordId permission is rejected fail-closed.
        await expectLater(
          () => _rpcJson(
            scopedClientPeer,
            WorkspaceBridge.orchestratorSnapshotMethod,
            {'session': coordId},
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );
        await expectLater(
          () => _rpcJson(
            scopedClientPeer,
            WorkspaceBridge.orchestratorStopMemberMethod,
            {'session': coordId, 'member': 'worker-v3'},
          ),
          throwsA(
            isA<V3ProtocolException>().having(
              (e) => e.code,
              'code',
              proto.ErrorCode.ERROR_CODE_PERMISSION_REQUIRED,
            ),
          ),
        );

        // Missing board returns found=false without throwing.
        final missingSnap = await _rpcJson(
          clientPeer,
          WorkspaceBridge.orchestratorSnapshotMethod,
          {'session': 'non-existent-session'},
        );
        expect(missingSnap['found'], isFalse);
        expect(missingSnap['snapshot'], isNull);

        // Stop all members when member is omitted / 'all'.
        final stopAllResp = await _rpcJson(
          clientPeer,
          WorkspaceBridge.orchestratorStopMemberMethod,
          {'session': coordId, 'member': 'all'},
        );
        expect(stopAllResp['ok'], isTrue);
        expect(fakeHost.stopAllCount, 1);

        // Away -> foreground transition pushes fresh sync.board_snapshot catch-up.
        await _rpcJson(clientPeer, 'away', {'away': true});
        pushes.clear();
        await _rpcJson(clientPeer, 'away', {'away': false});
        await _waitUntil(
          () => pushes.any((p) => p.method == 'sync.board_snapshot'),
        );

        // 1-RTT read-only snapshot refresh returns fresh board snapshot.
        final freshSnap = await _rpcJson(
          clientPeer,
          WorkspaceBridge.orchestratorSnapshotMethod,
          {'session': coordId},
        );
        expect(freshSnap['found'], isTrue);
        expect((freshSnap['snapshot'] as Map)['title'], 'V3 Live Board');

        // 0-RTT early data rejects mutating stopMember and retryCoordinator RPCs.
        final earlyPeerId = devId('c');
        policyStore.grant(
          earlyPeerId,
          CapabilityGrant(scope: MeshScope.sessionRead),
        );
        policyStore.grant(
          earlyPeerId,
          CapabilityGrant(scope: MeshScope.sessionInteract),
        );
        final (earlyClientConn, earlyServerConn) = MemoryV3Connection.pair(
          a: earlyPeerId,
          b: 'host',
          negotiatedAlpn: proto.alpnV3,
          isEarlyData: true,
          handshakeConfirmed: false,
        );
        final earlyServerPeer = service.createPeer(
          earlyPeerId,
          earlyServerConn,
          authGuard: authGuard,
        );
        final earlyClientPeer = V3Peer(connection: earlyClientConn);
        try {
          await expectLater(
            () => earlyClientPeer.callRpc(
              WorkspaceBridge.orchestratorStopMemberMethod,
              _encodeJson({'session': coordId, 'member': 'worker-v3'}),
              idempotent: true,
            ),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              ),
            ),
          );
          await expectLater(
            () => earlyClientPeer.callRpc(
              WorkspaceBridge.orchestratorRetryCoordinatorMethod,
              _encodeJson({'session': coordId}),
              idempotent: true,
            ),
            throwsA(
              isA<V3ProtocolException>().having(
                (e) => e.code,
                'code',
                proto.ErrorCode.ERROR_CODE_INVALID_ARGUMENT,
              ),
            ),
          );
        } finally {
          await earlyClientPeer.close();
          await earlyServerPeer.close();
        }
      } finally {
        await clientPeer.close();
        await serverPeer.close();
        await scopedClientPeer.close();
        await scopedServerPeer.close();
      }
    });

    test('explicitly subscribed disabled historical board watcher survives catalog projection', () async {
      final peerId = devId('d');
      policyStore.grant(peerId, CapabilityGrant(scope: MeshScope.sessionRead));

      coordThread.session.enterOrchestratorMode();
      final runtime = coordThread.session.orchestrator;
      coordThread.session.exitOrchestratorMode();
      expect(runtime.isEnabled, isFalse);
      expect(runtime.hasActivity, isFalse);

      final (serverConn, clientConn) = MemoryV3Connection.pair();
      final serverPeer = service.createPeer(
        peerId,
        serverConn,
        authGuard: authGuard,
      );
      final pushes = <V3PushMessage>[];
      final clientPeer = V3Peer(connection: clientConn, onPush: pushes.add);
      try {
        final subResp = await _rpcJson(clientPeer, 'orchestrator.subscribe', {
          'boardKey': coordId,
          'sinceSeq': 0,
        });
        expect(subResp['kind'], 'board_delta');
        expect((subResp['snapshot'] as Map)['isEnabled'], isFalse);

        // Catalog projection must not dispose the watcher of an explicitly
        // subscribed runtime just because it is disabled and inactive.
        await service.projectCatalog();

        pushes.clear();
        await runtime.setTitle('Historical Exited Board');
        await _waitUntil(
          () => pushes.any((p) {
            if (p.method != 'sync.board_snapshot') return false;
            return _decodeJson(p.payload)['title'] == 'Historical Exited Board';
          }),
        );

        // A second event after another projection still reaches the peer.
        await service.projectCatalog();
        pushes.clear();
        await runtime.postMessage(from: 'worker-hist', text: 'Still watched');
        await _waitUntil(
          () => pushes.any((p) {
            if (p.method != 'sync.board_snapshot') return false;
            final text = utf8.decode(p.payload);
            return text.contains('Still watched');
          }),
        );
      } finally {
        await clientPeer.close();
        await serverPeer.close();
      }
    });
  });
}
