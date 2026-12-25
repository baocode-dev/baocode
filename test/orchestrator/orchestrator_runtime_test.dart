import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_runtime.dart';
import 'package:baocode/orchestrator/orchestrator_session_store.dart';
import 'package:baocode/orchestrator/scheduler_file.dart';
import 'package:flutter_test/flutter_test.dart';

const _customDefaultMode = OrchestratorMode(
  id: 'custom-default',
  name: '自定义编排器',
  description: 'Codex 开发 · Antigravity 审查',
  roles: [
    OrchestratorRole(
      id: 'dev',
      stage: OrchestratorRoleStage.build,
      name: '开发',
      duty: '并行写实现与单测',
      agentId: 'codex',
      agentLabel: 'Codex',
      model: 'gpt-5.4-codex',
      countPolicy: OrchestratorCountPolicy.upToTwo,
      permission: OrchestratorRolePermission.write,
    ),
    OrchestratorRole(
      id: 'rev',
      stage: OrchestratorRoleStage.verify,
      name: '审查',
      duty: '只读查 diff 与全量测试',
      agentId: 'antigravity',
      agentLabel: 'Antigravity',
      model: 'gemini-4-neon-high',
      countPolicy: OrchestratorCountPolicy.fixedOne,
      permission: OrchestratorRolePermission.readOnly,
    ),
  ],
  rules: OrchestratorRules(
    reviewGate: true,
    isolateBranch: true,
    autoFallback: true,
    maxRejects: 3,
  ),
);

const _codeAndTestMode = OrchestratorMode(
  id: 'code-and-test',
  name: '写测分离',
  description: 'Claude 功能实现 · Antigravity 测试找茬',
  roles: [
    OrchestratorRole(
      id: 'impl',
      stage: OrchestratorRoleStage.build,
      name: '功能实现',
      duty: '实现业务代码',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'claude-sonnet-4-6',
      countPolicy: OrchestratorCountPolicy.fixedOne,
      permission: OrchestratorRolePermission.write,
    ),
    OrchestratorRole(
      id: 'qa',
      stage: OrchestratorRoleStage.verify,
      name: '测试找茬',
      duty: '写边界单测与找茬',
      agentId: 'antigravity',
      agentLabel: 'Antigravity',
      model: 'gemini-4-neon-high',
      countPolicy: OrchestratorCountPolicy.fixedOne,
      permission: OrchestratorRolePermission.testOnly,
    ),
  ],
  rules: OrchestratorRules(
    reviewGate: true,
    isolateBranch: false,
    autoFallback: true,
    maxRejects: 2,
  ),
);

class _RecordingHost implements OrchestratorHostDelegate {
  final List<({String memberId, String brief, bool isolateBranch})> spawns = [];
  final List<({String to, String from, String message, bool isUserDirect})>
  memberDispatches = [];
  final List<({String from, String message})> coordinatorDispatches = [];
  final List<({String memberId, String agentId, String model, String brief})>
  handovers = [];
  final List<String> merges = [];
  final List<({String memberId, bool force})> stops = [];

  final Map<String, int> aheadCommitsByMember = {};

  @override
  void attachRuntime(OrchestratorRuntime runtime) {}

  @override
  void detachRuntime() {}

  @override
  List<OrchestratorAgentOption> listAvailableAgents() =>
      NoopOrchestratorHostDelegate.defaultAgents();

  @override
  Future<OrchestratorSpawnResult> spawnWorker({
    required OrchestratorMemberState member,
    required String brief,
    required bool isolateBranch,
  }) async {
    spawns.add((
      memberId: member.id,
      brief: brief,
      isolateBranch: isolateBranch,
    ));
    return OrchestratorSpawnResult(
      threadId: 'thread-${member.id}',
      worktreePath: isolateBranch ? '/tmp/wt-${member.id}' : null,
      worktreeBranch: isolateBranch ? 'orch/${member.id}' : null,
    );
  }

  @override
  Future<void> dispatchToMember({
    required OrchestratorMemberState targetMember,
    required String from,
    required String message,
    bool isUserDirect = false,
  }) async {
    memberDispatches.add((
      to: targetMember.id,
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

  @override
  Future<String?> handoverMember({
    required OrchestratorMemberState member,
    required String newAgentId,
    required String newAgentLabel,
    required String newModel,
    required String handoverBrief,
  }) async {
    handovers.add((
      memberId: member.id,
      agentId: newAgentId,
      model: newModel,
      brief: handoverBrief,
    ));
    return 'thread-${member.id}-healed';
  }

  @override
  Future<int> unmergedCommitCount(OrchestratorMemberState member) async =>
      aheadCommitsByMember[member.id] ?? (member.hasUnmergedCommits ? 1 : 0);

  @override
  Future<String> mergeMemberWorktree(OrchestratorMemberState member) async {
    merges.add(member.id);
    aheadCommitsByMember[member.id] = 0;
    return 'Merged ${member.worktreeBranch ?? member.id}';
  }

  int stopAllCount = 0;

  @override
  Future<void> stopMember(
    OrchestratorMemberState member, {
    bool force = false,
  }) async {
    stops.add((memberId: member.id, force: force));
  }

  @override
  void stopAllMembers() {
    stopAllCount++;
  }

  @override
  Object? sessionForMember(String memberId) => null;

  @override
  Object? ensureMemberSession(OrchestratorMemberState member) => null;
}

void main() {
  tearDown(() {
    OrchestratorRuntimeRegistry.clear();
  });

  group('Conversational Mode Designer', () {
    test(
      'startDesign -> refineDraftFromPrompt -> inline edits -> saveDraft',
      () async {
        final runtime = OrchestratorRuntime();
        addTearDown(runtime.dispose);

        runtime.startDesign();
        expect(runtime.isDesigning, isTrue);
        expect(runtime.draft, isNull);
        expect(OrchestratorRuntime.defaultDesignQuickIntents, isEmpty);
        expect(runtime.timeline, isEmpty);

        // Natural language prompt creates live blueprint card.
        final draft = runtime.refineDraftFromPrompt(
          '写 Flutter 和后端接口，Claude 写 UI、Codex 写后端，最后 Gemini 严审并跑测试',
        );
        expect(draft.mode.name, '全栈稳健队');
        expect(draft.mode.buildRoles.length, 2);
        expect(draft.mode.verifyRoles.length, 1);
        expect(draft.isSaved, isFalse);

        // Iterative refinement: add test role, switch reviewer to Opus, economical builders.
        runtime.refineDraftFromPrompt('加个专门补边界单测的测试角色');
        expect(runtime.draft!.mode.roles.length, 4);

        runtime.refineDraftFromPrompt('把审查换成 Opus');
        expect(runtime.draft!.mode.verifyRoles.first.model, 'claude-opus-4-6');

        runtime.refineDraftFromPrompt('执行角色全部换成省钱模型');
        for (final buildRole in runtime.draft!.mode.buildRoles) {
          expect(buildRole.model, 'gpt-5.4-mini');
        }

        // Inline node editing (zero latency).
        final firstRoleId = runtime.draft!.mode.roles.first.id;
        runtime.selectEditingNode(firstRoleId);
        expect(runtime.draft!.editingNodeId, firstRoleId);

        runtime.updateDraftName('我的主力全栈队');
        runtime.updateDraftRole(
          firstRoleId,
          agentId: 'claude-code',
          model: 'claude-sonnet-4-6',
          countPolicy: OrchestratorCountPolicy.upToThree,
        );
        runtime.updateDraftLeader(
          strategy: OrchestratorLeaderStrategy.fixed,
          agentId: 'claude-code',
          model: 'claude-opus-4-6',
        );
        runtime.updateDraftRules(maxRejects: 5, isolateBranch: false);

        expect(runtime.draft!.mode.name, '我的主力全栈队');
        expect(runtime.draft!.mode.roles.first.agentId, 'claude-code');
        expect(
          runtime.draft!.mode.roles.first.countPolicy,
          OrchestratorCountPolicy.upToThree,
        );
        expect(
          runtime.draft!.mode.leader.strategy,
          OrchestratorLeaderStrategy.fixed,
        );
        expect(runtime.draft!.mode.rules.maxRejects, 5);
        expect(runtime.draft!.mode.rules.isolateBranch, isFalse);

        // Remove roles down to minimum 1 (refuses removing last role).
        while (runtime.draft!.mode.roles.length > 1) {
          expect(
            runtime.removeDraftRole(runtime.draft!.mode.roles.last.id),
            isTrue,
          );
        }
        expect(
          runtime.removeDraftRole(runtime.draft!.mode.roles.first.id),
          isFalse,
        );

        // Save draft in memory and switch into active mode.
        final saved = await runtime.saveDraft();
        expect(saved, isNotNull);
        expect(runtime.draft!.isSaved, isTrue);
        expect(runtime.activeMode?.id, saved!.id);
        expect(saved.name, '我的主力全栈队');

        runtime.startWithSavedMode();
        expect(runtime.isDesigning, isFalse);
        expect(runtime.activeMode?.id, saved.id);
      },
    );

    test('startDesign loads existing mode into blueprint card', () {
      final runtime = OrchestratorRuntime();
      addTearDown(runtime.dispose);

      runtime.startDesign(existingMode: _codeAndTestMode);
      expect(runtime.isDesigning, isTrue);
      expect(runtime.draft, isNotNull);
      expect(runtime.draft!.isEditingExisting, isTrue);
      expect(runtime.draft!.mode.name, '写测分离');
      expect(runtime.timeline.last, isA<OrchestratorBlueprintItem>());
    });
  });

  group('files_owned Overlap Guard', () {
    test('detects overlapping paths, directories, and globs accurately', () {
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/sms_service.dart',
          'lib/auth/sms_service.dart',
        ),
        isTrue,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth',
          'lib/auth/sms_service.dart',
        ),
        isTrue,
      );
      expect(
        OrchestratorRuntime.pathsOverlap('lib/auth', 'lib/author.dart'),
        isFalse,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/**',
          'lib/auth/sub/sms.dart',
        ),
        isTrue,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/*.dart',
          'lib/auth/sms_service.dart',
        ),
        isTrue,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/*.dart',
          'lib/auth/sub/sms.dart',
        ),
        isFalse,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/login_*.dart',
          'lib/auth/login_view.dart',
        ),
        isTrue,
      );
      expect(
        OrchestratorRuntime.pathsOverlap(
          'lib/auth/login_*.dart',
          'lib/auth/sms_service.dart',
        ),
        isFalse,
      );
    });

    test(
      'rejects overlapping parallel writers with actionable owner error',
      () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);

        await runtime.spawnMember(
          id: 'fe',
          name: '前端开发',
          role: '前端界面',
          agentId: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'Implement login phone view',
          filesOwned: ['lib/auth/login_phone_view.dart'],
        );

        // Overlapping writer fails with conflicting owner details.
        await expectLater(
          () => runtime.spawnMember(
            id: 'be',
            name: '后端开发',
            role: '后端接口',
            agentId: 'codex',
            model: 'gpt-5.4-codex',
            brief: 'Implement sms service',
            filesOwned: ['lib/auth/'],
          ),
          throwsA(
            isA<OrchestratorOwnershipConflictException>()
                .having((e) => e.conflictingOwnerId, 'ownerId', 'fe')
                .having((e) => e.conflictingOwnerName, 'ownerName', '前端开发')
                .having((e) => e.toString(), 'message', contains('前端开发 (fe)')),
          ),
        );

        // Disjoint writer succeeds.
        final be = await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '后端接口',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Implement sms service',
          filesOwned: [
            'lib/auth/sms_service.dart',
            'test/auth/sms_service_test.dart',
          ],
        );
        expect(be.worktreeBranch, 'orch/be');

        // Read-only verifier is never blocked by writers' locks.
        final rev = await runtime.spawnMember(
          id: 'rev',
          name: '审查验收',
          role: '审查',
          agentId: 'antigravity',
          model: 'gemini-4-neon-high',
          brief: 'Review diff and run tests',
          permission: OrchestratorRolePermission.readOnly,
          stage: OrchestratorRoleStage.verify,
          filesOwned: ['lib/auth/'],
        );
        expect(rev.permission, OrchestratorRolePermission.readOnly);
        expect(rev.worktreePath, isNull);
      },
    );
  });

  group(
    'Board Routing, Watchdog Auto-Heal, Decisions & Unmerged Kill Guard',
    () {
      test('routes peer posts, supports direct @member injection, and filters board reads', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        runtime.selectMode(_customDefaultMode);

        await runtime.spawnMember(
          id: 'fe',
          name: '前端开发',
          role: '前端',
          agentId: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'UI',
          filesOwned: ['lib/auth/login_phone_view.dart'],
        );
        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '后端',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Backend',
          filesOwned: ['lib/auth/sms_service.dart'],
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        );

        final p1 = runtime.postMessage(
          from: '前端开发',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.align,
          body: '错误码字段怎么定？',
        );
        expect(p1.seq, 1);
        expect(host.memberDispatches.length, 1);
        expect(host.memberDispatches.first.to, 'be');
        expect(host.memberDispatches.first.isUserDirect, isFalse);

        final p2 = runtime.postMessage(
          from: '后端开发',
          to: '前端开发',
          kind: OrchestratorBoardPostKind.reply,
          body: '返回 code: INVALID_OTP / RATE_LIMITED',
          refs: [1],
          files: const [
            OrchestratorFileRef(path: 'lib/auth/sms_contract.dart', added: 28),
          ],
        );
        expect(p2.seq, 2);

        // Direct @member mention bypasses coordinator.
        final parsed = runtime.parseUserMention('@后端开发 把手机号限流改成 60s');
        expect(parsed, isNotNull);
        expect(parsed!.target, '后端开发');
        expect(parsed.body, '把手机号限流改成 60s');

        await runtime.sendDirectToMember(parsed.target, parsed.body);
        expect(host.coordinatorDispatches, isEmpty);
        expect(host.memberDispatches.last.to, 'be');
        expect(host.memberDispatches.last.isUserDirect, isTrue);

        // Board filtering.
        expect(runtime.readBoard(since: 1).length, 1);
        expect(runtime.readBoard(seqs: [1]).single.seq, 1);
        expect(
          runtime.readBoard(kind: OrchestratorBoardPostKind.reply).single.seq,
          2,
        );
        expect(runtime.readBoard(agent: '后端开发').length, 2);
      });

      test('auto-heals rate-limited member to fallback packing brief, refs, and diff', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        runtime.selectMode(_customDefaultMode);

        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '后端',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Implement atomic rate limiter',
          filesOwned: ['lib/auth/sms_service.dart'],
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        );
        runtime.postMessage(
          from: '审查',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'lib/auth/sms_service.dart:84 缺少并发原子锁',
        );

        final heal = await runtime.handleMemberRateLimit(
          'be',
          reason: '429 rate limit exceeded',
          currentDiffSummary: 'lib/auth/sms_service.dart (+78 -10)',
        );

        expect(heal, isNotNull);
        expect(heal!.fromModel, 'gpt-5.4-codex');
        expect(heal.toAgent, 'Claude Code');
        expect(heal.toModel, 'claude-sonnet-4-6');
        expect(heal.contextRefs, [1]);

        expect(host.handovers.length, 1);
        expect(
          host.handovers.first.brief,
          contains('Implement atomic rate limiter'),
        );
        expect(host.handovers.first.brief, contains('#1'));
        expect(
          host.handovers.first.brief,
          contains('lib/auth/sms_service.dart (+78 -10)'),
        );

        final updated = runtime.memberByIdOrName('be')!;
        expect(updated.agentId, 'claude-code');
        expect(updated.model, 'claude-sonnet-4-6');
        expect(updated.failedOverFrom, 'gpt-5.4-codex');
        expect(runtime.timeline.last, isA<OrchestratorAutoHealItem>());
      });

      test('escalates to human decision card on maxRejects and resumes team on resolve', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        // 写测分离 has maxRejects = 2
        runtime.selectMode(_codeAndTestMode);

        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '功能实现',
          agentId: 'claude-code',
          model: 'claude-sonnet-4-6',
          brief: 'Implement sms',
          filesOwned: ['lib/auth/sms_service.dart'],
        );

        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 1 issue',
        );
        expect(runtime.pendingDecision, isNull);

        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 2 issue',
        );
        expect(runtime.phase, OrchestratorPhase.running);
        final pending = runtime.pendingDecision;
        expect(pending, isNotNull);
        expect(pending!.options.length, greaterThanOrEqualTo(2));

        final resolved = await runtime.resolveDecision(
          pending.id,
          optionId: pending.options.first.id,
          answer: pending.options.first.label,
        );
        expect(resolved?.isResolved, isTrue);
        expect(runtime.pendingDecision, isNull);
        expect(runtime.phase, OrchestratorPhase.running);
        expect(runtime.memberByIdOrName('be')!.rejectCount, 0);
        expect(host.memberDispatches.last.to, 'be');
        expect(host.memberDispatches.last.isUserDirect, isTrue);
      });

      test('blocks kill with unmerged commits unless forced, enforces reviewGate on merge, and builds delivery ledger', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        runtime.selectMode(_customDefaultMode);

        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '开发',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Backend',
          filesOwned: ['lib/auth/sms_service.dart'],
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        );
        await runtime.spawnMember(
          id: 'rev',
          name: '审查',
          role: '审查',
          agentId: 'antigravity',
          model: 'gemini-4-neon-high',
          brief: 'Review',
          permission: OrchestratorRolePermission.readOnly,
          stage: OrchestratorRoleStage.verify,
        );

        // Simulate unmerged commits in worktree.
        host.aheadCommitsByMember['be'] = 2;

        // Kill without force must fail.
        await expectLater(
          () => runtime.controlMember(
            memberId: 'be',
            action: OrchestratorControlAction.kill,
          ),
          throwsA(
            isA<OrchestratorUnmergedWorkException>()
                .having((e) => e.aheadCommits, 'ahead', 2)
                .having((e) => e.branch, 'branch', 'orch/be'),
          ),
        );

        // Merge before review_pass blocked by reviewGate.
        await expectLater(
          () => runtime.controlMember(
            memberId: 'be',
            action: OrchestratorControlAction.merge,
          ),
          throwsStateError,
        );

        // Verifier approves -> merge succeeds -> clean kill succeeds.
        runtime.postMessage(
          from: '审查',
          to: '指挥官',
          kind: OrchestratorBoardPostKind.reviewPass,
          body: '28/28 tests passed, approved.',
        );
        await runtime.controlMember(
          memberId: 'be',
          action: OrchestratorControlAction.merge,
        );
        expect(host.merges, ['be']);

        await runtime.controlMember(
          memberId: 'be',
          action: OrchestratorControlAction.kill,
        );
        expect(
          runtime.memberByIdOrName('be')!.status,
          OrchestratorMemberStatus.killed,
        );

        // Force kill overrides unmerged commits on another member.
        await runtime.spawnMember(
          id: 'tmp',
          name: '临时工',
          role: '开发',
          agentId: 'codex',
          model: 'gpt-5.4-mini',
          brief: 'Scratch',
          filesOwned: ['lib/tmp.dart'],
        );
        host.aheadCommitsByMember['tmp'] = 1;
        await runtime.controlMember(
          memberId: 'tmp',
          action: OrchestratorControlAction.kill,
          force: true,
        );
        expect(host.stops.last, (memberId: 'tmp', force: true));

        // Delivery summary ledger captures failover trail.
        final delivery = runtime.completeRun(
          headline: '已完成并合并到当前分支',
          highlights: ['前端完成手机号登录', '后端完成原子频控'],
          files: const [
            OrchestratorFileRef(
              path: 'lib/auth/sms_service.dart',
              added: 94,
              removed: 12,
            ),
          ],
          testsPassed: 28,
          testsTotal: 28,
        );
        expect(runtime.phase, OrchestratorPhase.completed);
        expect(delivery.testsPassed, 28);
        expect(delivery.ledger.any((l) => l.memberName == '后端开发'), isTrue);
        expect(runtime.timeline.last, isA<OrchestratorDeliveryItem>());
      });

      test('auto-surfaces decision card on decision post, respects autoFallback=false, and resolves via registry', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(
          host: host,
          sessionId: 'coord-99',
          cwd: '/tmp/repo-99',
        );
        addTearDown(runtime.dispose);

        expect(runtime.activeModeSystemNote(), isNull);
        runtime.startDesign();
        final designNote = runtime.activeModeSystemNote()!;
        expect(designNote, contains('Orchestrator Mode Designer'));
        expect(designNote, contains('NEVER call AskUserQuestion'));
        expect(designNote, contains('NEVER ask the user clarifying questions'));
        expect(designNote, contains('mcp__baocode__orchestrator_draft'));

        final noFallbackMode = _customDefaultMode.copyWith(
          rules: const OrchestratorRules(
            reviewGate: true,
                isolateBranch: true,
                autoFallback: false,
                maxRejects: 3,
              ),
            );
        runtime.selectMode(noFallbackMode);
        expect(runtime.activeModeSystemNote(), contains('自定义编排器'));

        final be = await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '开发',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Backend',
          filesOwned: ['lib/sms.dart'],
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        );

        // Registry resolves by coordinator session, worker session, and worktree cwd.
        expect(
          OrchestratorRuntimeRegistry.resolve(sessionId: 'coord-99'),
          same(runtime),
        );
        expect(
          OrchestratorRuntimeRegistry.resolve(sessionId: be.threadId),
          same(runtime),
        );
        expect(
          OrchestratorRuntimeRegistry.resolve(cwd: be.worktreePath),
          same(runtime),
        );

        // autoFallback=false prevents automatic failover and marks rateLimited.
        final heal = await runtime.handleMemberRateLimit('be', reason: '429');
        expect(heal, isNull);
        expect(
          runtime.memberByIdOrName('be')!.status,
          OrchestratorMemberStatus.rateLimited,
        );

        // Posting kind=decision auto-surfaces a Human Decision Card.
        runtime.postMessage(
          from: '后端开发',
          to: '指挥官',
          kind: OrchestratorBoardPostKind.decision,
          body: '短信验证码有效期选 5 分钟还是 10 分钟？',
        );
        expect(runtime.phase, OrchestratorPhase.running);
        expect(runtime.pendingDecision, isNotNull);
        expect(runtime.pendingDecision!.question, contains('5 分钟还是 10 分钟'));
      });

      test(
        'controlMember(switchTarget) binds new worker session in registry',
        () async {
          final host = _RecordingHost();
          final runtime = OrchestratorRuntime(host: host);
          addTearDown(runtime.dispose);

          await runtime.spawnMember(
            id: 'be',
            name: '后端开发',
            role: '后端',
            agentId: 'codex',
            model: 'gpt-5.4-codex',
            brief: 'Backend',
            filesOwned: ['lib/auth/sms_service.dart'],
          );

          await runtime.controlMember(
            memberId: 'be',
            action: OrchestratorControlAction.switchTarget,
            targetAgentId: 'claude-code',
            targetModel: 'claude-sonnet-4-6',
          );

          final updated = runtime.memberByIdOrName('be')!;
          expect(updated.threadId, 'thread-be-healed');
          expect(
            OrchestratorRuntimeRegistry.resolve(sessionId: 'thread-be-healed'),
            same(runtime),
          );
        },
      );

      test('resolveDecision handles switch_fallback and override_merge on maxRejects', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        // 写测分离 has maxRejects = 2 and reviewGate = true
        runtime.selectMode(_codeAndTestMode);

        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '功能实现',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Implement sms service',
          filesOwned: ['lib/auth/sms_service.dart'],
          fallback: const OrchestratorFallback(
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
          ),
        );
        await runtime.spawnMember(
          id: 'rev',
          name: '测试找茬',
          role: '测试找茬',
          agentId: 'antigravity',
          model: 'gemini-4-neon-high',
          brief: 'Review',
          permission: OrchestratorRolePermission.readOnly,
          stage: OrchestratorRoleStage.verify,
        );

        // 2 rejects trigger maxRejects decision card.
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 1 defect',
        );
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 2 defect',
        );
        final dec1 = runtime.pendingDecision!;

        // Choosing switch_fallback performs handover onto fallback and binds new session.
        await runtime.resolveDecision(
          dec1.id,
          optionId: 'switch_fallback',
          answer: '切换替补模型接手重构',
        );
        expect(host.handovers.length, 1);
        expect(host.handovers.first.memberId, 'be');
        expect(host.handovers.first.model, 'claude-sonnet-4-6');
        expect(runtime.memberByIdOrName('be')!.model, 'claude-sonnet-4-6');
        expect(runtime.memberByIdOrName('be')!.rejectCount, 0);
        expect(
          OrchestratorRuntimeRegistry.resolve(sessionId: 'thread-be-healed'),
          same(runtime),
        );
        expect(runtime.autoHealEvents.length, 1);
        // Reviewer peer is also notified.
        expect(
          host.memberDispatches.any((d) => d.to == 'rev' && d.isUserDirect),
          isTrue,
        );

        // Trigger another maxRejects round and choose override_merge.
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 3 defect',
        );
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Round 4 defect',
        );
        final dec2 = runtime.pendingDecision!;
        host.coordinatorDispatches.clear();

        await runtime.resolveDecision(
          dec2.id,
          optionId: 'override_merge',
          answer: '采纳当前实现并放行合并',
        );
        expect(host.coordinatorDispatches.length, 1);
        expect(host.coordinatorDispatches.first.from, 'user');
        // Review gate is overridden for `be`, so merge succeeds without force: true.
        await runtime.controlMember(
          memberId: 'be',
          action: OrchestratorControlAction.merge,
        );
        expect(host.merges, ['be']);
      });

      test('resolveDecision(switch_fallback) notifies coordinator when no fallback configured', () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);
        runtime.selectMode(_codeAndTestMode);

        await runtime.spawnMember(
          id: 'be',
          name: '后端开发',
          role: '功能实现',
          agentId: 'codex',
          model: 'gpt-5.4-codex',
          brief: 'Implement sms service',
          filesOwned: ['lib/auth/sms_service.dart'],
        );
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Defect 1',
        );
        runtime.postMessage(
          from: '测试找茬',
          to: '后端开发',
          kind: OrchestratorBoardPostKind.reviewReject,
          body: 'Defect 2',
        );
        final dec = runtime.pendingDecision!;
        host.coordinatorDispatches.clear();

        await runtime.resolveDecision(
          dec.id,
          optionId: 'switch_fallback',
          answer: '切换替补模型接手重构',
        );
        expect(host.handovers, isEmpty);
        expect(host.coordinatorDispatches.length, 1);
      });
    },
  );

  group('Persistence, Non-Destructive Timeline & Registry Isolation', () {
    test(
      'startDesign preserves earlier saved blueprints and war-room cards',
      () async {
        final host = _RecordingHost();
        final runtime = OrchestratorRuntime(host: host);
        addTearDown(runtime.dispose);

        // Design & save first mode.
        runtime.startDesign(existingMode: _customDefaultMode);
        await runtime.saveDraft();
        runtime.startWithSavedMode();

        // Emit a war-room contract & peer message.
        runtime.publishContract(
          OrchestratorContract(
            id: 'c-persist',
            modeName: '自定义编排器',
            title: '开局分工',
            coordinatorLabel: 'Opus',
            createdAt: DateTime(2026, 12, 24, 15, 30),
            entries: const [],
          ),
        );
        runtime.postMessage(
          from: '开发',
          to: '审查',
          kind: OrchestratorBoardPostKind.handoff,
          body: '已完成提交',
        );
        expect(runtime.timeline.length, 3);

        // Starting another design session must NOT erase any previous cards.
        runtime.startDesign(existingMode: _codeAndTestMode);
        expect(runtime.timeline.length, 4);
        expect(
          runtime.timeline.whereType<OrchestratorBlueprintItem>().length,
          2,
        );
        expect(
          runtime.timeline.whereType<OrchestratorContractItem>().length,
          1,
        );
        expect(
          runtime.timeline.whereType<OrchestratorPeerMessageItem>().length,
          1,
        );
      },
    );

    test('toSnapshotJson / restoreSnapshotJson round-trips all cards and normalizes working members', () async {
      final host = _RecordingHost();
      final runtime = OrchestratorRuntime(host: host);
      addTearDown(runtime.dispose);

      runtime.startDesign(existingMode: _customDefaultMode);
      await runtime.saveDraft();
      runtime.startWithSavedMode();

      runtime.publishContract(
        OrchestratorContract(
          id: 'c-snap',
          modeName: '自定义编排器',
          title: '分工契约',
          coordinatorLabel: 'Opus',
          createdAt: DateTime(2026, 12, 24, 16, 0),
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
      await runtime.spawnMember(
        id: 'fe',
        name: '前端开发',
        role: '开发',
        agentId: 'claude-code',
        model: 'claude-sonnet-4-6',
        brief: 'Implement UI',
        filesOwned: ['lib/ui.dart'],
      );
      await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '开发',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'Implement sms',
        filesOwned: ['lib/sms.dart'],
      );
      runtime.postMessage(
        from: '后端开发',
        to: '指挥官',
        kind: OrchestratorBoardPostKind.handoff,
        body: '接口就绪',
      );

      final snap = runtime.toSnapshotJson();

      final restored = OrchestratorRuntime(host: _RecordingHost());
      addTearDown(restored.dispose);
      expect(restored.restoreSnapshotJson(snap), isTrue);

      expect(restored.activeMode?.id, _customDefaultMode.id);
      expect(restored.timeline.length, 3);
      expect(restored.timeline[0], isA<OrchestratorBlueprintItem>());
      expect(restored.timeline[1], isA<OrchestratorContractItem>());
      expect(restored.timeline[2], isA<OrchestratorPeerMessageItem>());
      expect(
        restored.memberByIdOrName('fe')!.status,
        OrchestratorMemberStatus.idle,
      );
      expect(
        restored.memberByIdOrName('be')!.status,
        OrchestratorMemberStatus.waiting,
      );
      expect(restored.phase, OrchestratorPhase.idle);

      // Next post continues monotonically above restored seq.
      final next = restored.postMessage(
        from: '指挥官',
        to: '后端开发',
        kind: OrchestratorBoardPostKind.reply,
        body: '继续',
      );
      expect(next.seq, 2);
    });

    test('idle sibling runtime in same cwd never steals registry resolution from active runtime', () {
      final active = OrchestratorRuntime(
        sessionId: 'sess-a',
        cwd: '/repo/same',
      );
      addTearDown(active.dispose);
      active.startDesign();

      final idleSibling = OrchestratorRuntime(
        sessionId: 'sess-b',
        cwd: '/repo/same',
      );
      addTearDown(idleSibling.dispose);

      expect(
        OrchestratorRuntimeRegistry.resolve(cwd: '/repo/same'),
        same(active),
      );
      expect(
        OrchestratorRuntimeRegistry.resolve(sessionId: 'sess-b'),
        same(idleSibling),
      );
      expect(OrchestratorRuntimeRegistry.resolve(), same(active));
    });

    test('recordHumanIntervention logs objective board post and notifies coordinator without double-dispatch', () async {
      final host = _RecordingHost();
      final runtime = OrchestratorRuntime(host: host);
      addTearDown(runtime.dispose);

      await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '后端',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: 'Implement sms',
        filesOwned: ['lib/sms.dart'],
      );

      // Direct takeover inside member drawer (already sent to live ChatSession).
      final post1 = await runtime.recordHumanIntervention(
        memberIdOrName: 'be',
        message: '频控改成手机号+IP双维度',
        deliveredDirectly: true,
      );
      expect(post1.kind, OrchestratorBoardPostKind.humanIntervention);
      expect(post1.from, '你');
      expect(post1.to, '后端开发');
      expect(host.memberDispatches, isEmpty);
      expect(host.coordinatorDispatches, hasLength(1));
      expect(host.coordinatorDispatches.single.message, contains('人工介入'));
      expect(
        host.coordinatorDispatches.single.message,
        contains('频控改成手机号+IP双维度'),
      );
      expect(runtime.memberByIdOrName('be')!.traces.last.kind, 'human');

      // Intervention via fallback (not delivered directly): dispatches to member AND coordinator.
      final post2 = await runtime.recordHumanIntervention(
        memberIdOrName: 'be',
        message: '补一个并发单测',
        deliveredDirectly: false,
      );
      expect(post2.seq, 2);
      expect(host.memberDispatches, hasLength(1));
      expect(host.memberDispatches.single.to, 'be');
      expect(host.memberDispatches.single.isUserDirect, isTrue);
      expect(host.coordinatorDispatches, hasLength(2));
    });

    test('effort persists across JSON/snapshots and updateActiveMode updates in place without entering design mode', () async {
      final runtime = OrchestratorRuntime();
      addTearDown(runtime.dispose);

      const base = _customDefaultMode;
      runtime.selectMode(base);
      expect(runtime.isDesigning, isFalse);

      // Update model and thinking effort on activeMode in Standby.
      final updatedRoles = [
        base.roles.first.copyWith(model: 'gpt-5.4-mini', effort: 'xhigh'),
        ...base.roles.skip(1),
      ];
      final updated = await runtime.updateActiveMode(
        base.copyWith(
          leader: base.leader.copyWith(effort: 'medium'),
          roles: updatedRoles,
        ),
      );

      expect(runtime.isDesigning, isFalse);
      expect(runtime.activeMode?.roles.first.model, 'gpt-5.4-mini');
      expect(runtime.activeMode?.roles.first.effort, 'xhigh');
      expect(runtime.activeMode?.leader.effort, 'medium');
      expect(updated.roles.first.effort, 'xhigh');
      expect(runtime.activeModeSystemNote(), contains('effort: xhigh'));

      // Spawn member with explicit effort and verify snapshot round-trip.
      await runtime.spawnMember(
        id: 'be',
        name: '后端开发',
        role: '开发',
        agentId: 'codex',
        model: 'gpt-5.4-mini',
        effort: 'xhigh',
        brief: 'Implement sms',
        filesOwned: ['lib/sms.dart'],
      );
      expect(runtime.memberByIdOrName('be')!.effort, 'xhigh');

      final snap = runtime.toSnapshotJson();
      final restored = OrchestratorRuntime();
      addTearDown(restored.dispose);
      restored.restoreSnapshotJson(snap);

      expect(restored.activeMode?.roles.first.effort, 'xhigh');
      expect(restored.activeMode?.leader.effort, 'medium');
      expect(restored.memberByIdOrName('be')!.effort, 'xhigh');
    });

    test('activeModeSystemNote mandates team delegation even for non-coding questions and reflects active roster', () async {
      final runtime = OrchestratorRuntime();
      addTearDown(runtime.dispose);
      final debateMode = const OrchestratorMode(
        id: 'debate-mode',
        name: '左右脑互博',
        description: '左搏出招 · 右搏拆招',
        roles: [
          OrchestratorRole(
            id: 'left',
            stage: OrchestratorRoleStage.build,
            name: '左搏·出招',
            duty: '给出论证并反击',
            agentId: 'claude-code',
            agentLabel: 'claude-code',
            model: '@provider/deepseek-v4.1-flash',
            effort: 'xhigh',
          ),
          OrchestratorRole(
            id: 'right',
            stage: OrchestratorRoleStage.verify,
            name: '右搏·拆招',
            duty: '专职挑刺并决定 review_pass 或 review_reject',
            agentId: 'claude-code',
            agentLabel: 'claude-code',
            model: '@provider/deepseek-v4.1-flash-zy',
            effort: 'xhigh',
            permission: OrchestratorRolePermission.readOnly,
          ),
        ],
      );
      runtime.selectMode(debateMode);

      final coldNote = runtime.activeModeSystemNote()!;
      expect(coldNote, contains('Active BaoCode Orchestrator Mode: "左右脑互博"'));
      expect(coldNote, contains('Mode description: 左搏出招 · 右搏拆招'));
      expect(coldNote, contains('id="left"'));
      expect(coldNote, contains('id="right"'));
      expect(coldNote, contains('effort: xhigh'));
      expect(
        coldNote,
        contains('OVERRIDES any default habit or personal rule'),
      );
      expect(coldNote, contains('NEVER answer the user\'s question'));
      expect(coldNote, contains('omit files_owned and set worktree: false'));
      expect(coldNote, contains('Active teammates: none yet'));
      expect(coldNote, isNot(contains('purely asking a quick question')));
      expect(coldNote, isNot(contains('[human_intervention]')));
      expect(coldNote, contains('NEVER fabricate, simulate, or role-play'));

      await runtime.spawnMember(
        id: 'left',
        name: '左搏·出招',
        role: '左搏·出招',
        agentId: 'claude-code',
        model: '@provider/deepseek-v4.1-flash',
        effort: 'xhigh',
        brief: '论证先有鸡还是先有蛋',
      );
      final liveNote = runtime.activeModeSystemNote()!;
      expect(liveNote, contains('Active teammates (already alive'));
      expect(liveNote, contains('左搏·出招 (id="left"'));
    });

    test('finishCoordinatorTurnIfIdle resets running coordinator when no member spawned, but preserves running when members exist', () async {
      final runtime = OrchestratorRuntime();
      addTearDown(runtime.dispose);
      runtime.selectMode(_customDefaultMode);

      runtime.beginCoordinatorTurn(prompt: '你好');
      expect(runtime.phase, OrchestratorPhase.running);
      runtime.finishCoordinatorTurnIfIdle();
      expect(runtime.phase, OrchestratorPhase.idle);

      runtime.beginCoordinatorTurn(prompt: '实现登录');
      await runtime.spawnMember(
        id: 'dev',
        name: '开发',
        role: '开发',
        agentId: 'codex',
        model: 'gpt-5.4-codex',
        brief: '写登录逻辑',
      );
      runtime.finishCoordinatorTurnIfIdle();
      expect(runtime.phase, OrchestratorPhase.running);
    });
  });

  group('Orchestrator v2: 4-phase state machine, ContextReminderBuilder, Gatekeeper & persistence', () {
    test('4-phase lifecycle (idle -> drafting -> running -> completed), file watcher, canvas write-back, and single-consumption pendingEvents', () async {
      final storage = MemorySchedulerFileStorage();
      final sf = SchedulerFile(
        storage: storage,
        clock: () => DateTime(2026, 12, 25, 11, 0, 0),
      );
      final runtime = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-v2-1',
        cwd: '/tmp/v2-proj',
      );
      addTearDown(runtime.dispose);

      // 1. idle phase reminder contains allocated schedulerPath, local catalog, schema with fallback="auto" & NO permission.
      final paths = runtime.enterOrchestratorMode();
      expect(runtime.phase, OrchestratorPhase.idle);
      expect(runtime.autoConfirm, isFalse);
      final idleReminder = runtime.buildCoordinatorReminder()!;
      expect(idleReminder, contains(paths.schedulerPath));
      expect(idleReminder, contains('"fallback":"auto"'));
      expect(idleReminder, contains('NO "permission"'));
      expect(idleReminder, contains('Do NOT call session_new'));

      // 2. Agent writes .scheduler via native Write -> watcher reloads & transitions idle -> drafting!
      const draftedFrame = SchedulerFrame(
        title: '搜索服务重构',
        roles: [
          OrchestratorRole(
            id: 'search_be',
            stage: OrchestratorRoleStage.build,
            name: '检索引擎',
            duty: '构建倒排索引与查询接口',
            agentId: 'codex',
            agentLabel: 'Codex',
            model: 'gpt-5.4-codex',
            effort: 'high',
            countPolicy: OrchestratorCountPolicy.upToTwo,
          ),
          OrchestratorRole(
            id: 'qa',
            stage: OrchestratorRoleStage.verify,
            name: '质检员',
            duty: '只读核查并发安全与基准测试',
            agentId: 'antigravity',
            agentLabel: 'Antigravity',
            model: 'gemini-4-neon-high',
            countPolicy: OrchestratorCountPolicy.fixedOne,
          ),
        ],
        rules: OrchestratorRules(
          reviewGate: true,
          isolateBranch: true,
          maxRejects: 2,
        ),
      );
      await storage.writeExternal(
        paths.schedulerPath,
        draftedFrame.toPrettyJson(),
      );
      await Future<void>.delayed(Duration.zero);
      expect(runtime.phase, OrchestratorPhase.drafting);
      expect(runtime.frame?.title, '搜索服务重构');

      // 3. User edits a role on canvas -> atomic write-back + [画布修改] in pendingEvents.
      final updatedRoles = [
        draftedFrame.roles.first.copyWith(model: 'gpt-5.4-mini'),
        draftedFrame.roles.last,
      ];
      await runtime.updateFrameFromCanvas(
        draftedFrame.copyWith(roles: updatedRoles),
      );
      expect(runtime.pendingEvents, hasLength(1));
      expect(runtime.pendingEvents.single, contains('[画布修改]'));
      expect(runtime.pendingEvents.single, contains('gpt-5.4-mini'));

      final persistedOnDisk = await sf.readScheduler(paths.schedulerPath);
      expect(persistedOnDisk?.roles.first.model, 'gpt-5.4-mini');

      // Drafting reminder consumes pendingEvents once and instructs native Edit.
      final draftReminder1 = runtime.buildCoordinatorReminder()!;
      expect(draftReminder1, contains(paths.schedulerPath));
      expect(draftReminder1, contains('native Edit'));
      expect(draftReminder1, contains('[画布修改]'));
      expect(runtime.pendingEvents, isEmpty);

      final draftReminder2 = runtime.buildCoordinatorReminder()!;
      expect(draftReminder2, isNot(contains('[画布修改]')));

      // 4. Confirm transitions drafting -> running & emits one-shot started note with DYNAMIC first role!
      runtime.confirmScheduler();
      expect(runtime.phase, OrchestratorPhase.running);
      expect(runtime.hasPendingStartedNote, isTrue);

      final startedNote = runtime.buildCoordinatorReminder()!;
      expect(runtime.hasPendingStartedNote, isFalse);
      expect(startedNote, contains('session_new'));
      expect(startedNote, contains('检索引擎'));
      expect(startedNote, contains('gpt-5.4-mini'));
      expect(startedNote, contains('其余参数以工具 schema 为准'));
      expect(startedNote, contains(paths.boardPath));
      expect(startedNote, contains('board_write'));
      expect(startedNote, contains('Coordinator-only'));

      // Verify startedNote is strictly dynamic (never hardcoded!) with a totally different first role.
      final altStarted = ContextReminderBuilder.startedNote(
        schedulerPath: '/x/schedulers/other.scheduler',
        boardPath: '/x/schedulers/other.board.md',
        frame: const SchedulerFrame(
          title: '算法优化',
          roles: [
            OrchestratorRole(
              id: 'ml',
              stage: OrchestratorRoleStage.build,
              name: '内核调优师',
              duty: 'SIMD 加速',
              agentId: 'antigravity',
              agentLabel: 'Antigravity',
              model: 'gemini-4-carbon',
              effort: 'xhigh',
            ),
          ],
        ),
      );
      expect(altStarted, contains('内核调优师'));
      expect(altStarted, contains('gemini-4-carbon'));
      expect(altStarted, isNot(contains('gpt-5.4')));
      expect(altStarted, isNot(contains('检索引擎')));

      // 5. Subsequent running reminder shows Todo progress using ONLY short names (ZERO UUIDs!).
      const rawUuid = '550e8400-e29b-41d4-a716-446655440000';
      runtime.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '检索引擎',
          roleName: '检索引擎',
          roleId: 'search_be',
          stage: OrchestratorRoleStage.build,
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-mini',
          sessionId: rawUuid,
          status: OrchestratorMemberStatus.working,
          worktreeBranch: 'orch/search_be',
          filesOwned: ['lib/search/'],
        ),
      );
      await runtime.writeBoardEntry(
        authorShortName: '检索引擎',
        section: '接口约定',
        content: '查询接口返回 RankedHit 列表',
      );
      runtime.recordPendingEvent('[限流接力] 检索引擎已切换模型');

      final runningNote = runtime.buildCoordinatorReminder()!;
      expect(runningNote, contains('检索引擎'));
      expect(runningNote, isNot(contains(rawUuid)));
      expect(runningNote, contains('1 entries'));
      expect(runningNote, contains('RankedHit'));
      expect(runningNote, contains('[限流接力]'));
      expect(runningNote, contains('Open Gates Before Complete'));
      expect(runningNote, contains('运行中节点'));
      expect(runningNote, contains('未通过审查'));
      expect(runningNote, contains('未合并的 worktree 分支'));
    });

    test('autoConfirm skips drafting pause and immediately locks scheduler into running', () async {
      final storage = MemorySchedulerFileStorage();
      final sf = SchedulerFile(storage: storage);
      final runtime = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-auto',
        cwd: '/tmp/auto',
      );
      addTearDown(runtime.dispose);

      final paths = runtime.enterOrchestratorMode(autoConfirm: true);
      expect(runtime.autoConfirm, isTrue);

      await storage.writeExternal(
        paths.schedulerPath,
        const SchedulerFrame(
          title: '自动执行',
          roles: [
            OrchestratorRole(
              id: 'dev',
              stage: OrchestratorRoleStage.build,
              name: '开发',
              duty: '写代码',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ).toPrettyJson(),
      );
      await Future<void>.delayed(Duration.zero);

      expect(runtime.phase, OrchestratorPhase.running);
      expect(runtime.hasPendingStartedNote, isTrue);
    });

    test('unique short-name allocator & workerIdentityNote enforce peer roster, board_write, unattended statement, verify read-only, and no merge/complete', () {
      final runtime = OrchestratorRuntime(
        schedulerFile: SchedulerFile(storage: MemorySchedulerFileStorage()),
        sessionId: 'coord-names',
      );
      addTearDown(runtime.dispose);

      expect(runtime.allocateNodeShortName('前端'), '前端');
      runtime.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '前端',
          roleName: '前端',
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-sonnet-4-6',
          sessionId: 'sid-fe-1',
        ),
      );
      expect(runtime.allocateNodeShortName('前端'), '前端-2');
      runtime.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '前端-2',
          roleName: '前端',
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-sonnet-4-6',
          sessionId: 'sid-fe-2',
        ),
      );
      expect(runtime.allocateNodeShortName('前端'), '前端-3');
      expect(runtime.allocateNodeShortName('后端'), '后端');

      final buildNote = ContextReminderBuilder.workerIdentityNote(
        assignedName: '前端-2',
        role: const OrchestratorRole(
          id: 'fe',
          stage: OrchestratorRoleStage.build,
          name: '前端',
          duty: '构建表单页',
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-sonnet-4-6',
        ),
        boardPath: '/s/schedulers/run.board.md',
        peerRoster: const ['指挥官', '前端', '前端-2', '审查'],
        filesOwned: const ['lib/ui/form.dart'],
      );
      expect(buildNote, contains(orchestratorInternalSessionMarker));
      expect(buildNote, contains('前端-2'));
      expect(buildNote, contains('指挥官、前端、前端-2、审查'));
      expect(buildNote, contains('session_send'));
      expect(buildNote, contains('board_write'));
      expect(
        buildNote,
        contains(
          '你处于无人关注、静默完全权限的后台协作环境，严禁向用户提问或等待确认，遇分歧或阻塞直接发消息给队友或指挥官并写共识板',
        ),
      );
      expect(buildNote, contains('严禁自行合并主分支'));
      expect(buildNote, isNot(contains('只读审查约束')));

      final verifyNote = ContextReminderBuilder.workerIdentityNote(
        assignedName: '审查',
        role: const OrchestratorRole(
          id: 'rev',
          stage: OrchestratorRoleStage.verify,
          name: '审查',
          duty: '审查代码',
          agentId: 'antigravity',
          agentLabel: 'Antigravity',
          model: 'gemini-4-neon-high',
        ),
        boardPath: '/s/schedulers/run.board.md',
        peerRoster: const ['指挥官', '前端', '审查'],
      );
      expect(verifyNote, contains('只读审查约束'));
      expect(verifyNote, contains('严禁自行合并主分支'));
    });

    test('OrchestratorGatekeeper enforces phase, files_owned overlap, role count cap, maxRejects send lock, reviewGate merge lock, and complete open gates', () async {
      final storage = MemorySchedulerFileStorage();
      final runtime = OrchestratorRuntime(
        schedulerFile: SchedulerFile(storage: storage),
        sessionId: 'coord-gate',
        cwd: '/tmp/gate',
      );
      addTearDown(runtime.dispose);

      runtime.enterOrchestratorMode();

      // Gate 1: idle blocks spawn.
      expect(
        () => OrchestratorGatekeeper.validateSpawn(runtime, roleName: '后端'),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'phase_not_running',
          ),
        ),
      );

      await runtime.updateFrameFromCanvas(
        const SchedulerFrame(
          title: 'Gate 测试',
          roles: [
            OrchestratorRole(
              id: 'be',
              stage: OrchestratorRoleStage.build,
              name: '后端',
              duty: '写后端',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
              countPolicy: OrchestratorCountPolicy.fixedOne,
            ),
            OrchestratorRole(
              id: 'fe',
              stage: OrchestratorRoleStage.build,
              name: '前端',
              duty: '写前端',
              agentId: 'claude-code',
              agentLabel: 'Claude Code',
              model: 'claude-sonnet-4-6',
              countPolicy: OrchestratorCountPolicy.upToTwo,
            ),
          ],
          rules: OrchestratorRules(
            reviewGate: true,
            isolateBranch: true,
            maxRejects: 2,
          ),
        ),
      );

      // Gate 1b: drafting still blocks spawn.
      expect(
        () => OrchestratorGatekeeper.validateSpawn(runtime, roleName: '后端'),
        throwsA(isA<OrchestratorGateException>()),
      );

      runtime.confirmScheduler();
      runtime.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          roleId: 'be',
          stage: OrchestratorRoleStage.build,
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          sessionId: 'sid-be',
          status: OrchestratorMemberStatus.working,
          worktreeBranch: 'orch/be',
          filesOwned: ['lib/api/'],
        ),
      );

      // Gate 2: countPolicy.fixedOne blocks spawning second 后端.
      expect(
        () => OrchestratorGatekeeper.validateSpawn(runtime, roleName: '后端'),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'role_count_limit',
          ),
        ),
      );

      // Gate 3: overlapping files_owned blocks spawning 前端 on lib/api/auth.dart.
      expect(
        () => OrchestratorGatekeeper.validateSpawn(
          runtime,
          roleName: '前端',
          filesOwned: const ['lib/api/auth.dart'],
        ),
        throwsA(isA<OrchestratorOwnershipConflictException>()),
      );

      // Gate 4: maxRejects blocks coordinator send until user override approval.
      runtime.applyReviewUpdates([
        (target: '后端', status: OrchestratorReviewStatus.rejected, note: '第1次打回'),
      ]);
      OrchestratorGatekeeper.validateSend(
        runtime,
        callerSessionId: 'coord-gate',
        targetSessionId: 'sid-be',
      );
      runtime.applyReviewUpdates([
        (target: '后端', status: OrchestratorReviewStatus.rejected, note: '第2次打回'),
      ]);
      expect(
        () => OrchestratorGatekeeper.validateSend(
          runtime,
          callerSessionId: 'coord-gate',
          targetSessionId: 'sid-be',
        ),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'max_rejects_reached',
          ),
        ),
      );
      runtime.approveRejectOverride('后端');
      OrchestratorGatekeeper.validateSend(
        runtime,
        callerSessionId: 'coord-gate',
        targetSessionId: 'sid-be',
      );

      // Gate 5: reviewGate blocks merge until passed unless force=true.
      expect(
        () => OrchestratorGatekeeper.validateMerge(
          runtime,
          target: '后端',
          force: false,
        ),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'review_gate_blocked',
          ),
        ),
      );
      OrchestratorGatekeeper.validateMerge(
        runtime,
        target: '后端',
        force: true,
      );

      // Gate 6: complete blocked until all open gates clear.
      expect(
        () => runtime.completeRunV2(headline: 'Premature'),
        throwsA(
          isA<OrchestratorGateException>().having(
            (e) => e.code,
            'code',
            'open_gates_remaining',
          ),
        ),
      );

      runtime.applyReviewUpdates([
        (target: '后端', status: OrchestratorReviewStatus.passed, note: 'OK'),
      ]);
      runtime.markNodeMerged('后端');
      final summary = runtime.completeRunV2(
        headline: '全部验证并合并',
        highlights: const ['通过全部测试'],
        testsPassed: 10,
        testsTotal: 10,
      );
      expect(runtime.phase, OrchestratorPhase.completed);
      expect(summary.headline, '全部验证并合并');
    });

    test('cold-start persistence & rehydration via OrchestratorSessionStore restores schedulerPath, boardPath, phase, autoConfirm, frame, nodes, and boardEntryCount', () async {
      final sessionStore = OrchestratorSessionStore(
        storage: MemoryOrchestratorSessionStorage(),
      );
      final sf = SchedulerFile(storage: MemorySchedulerFileStorage());

      final rt1 = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-cold',
        cwd: '/tmp/cold-proj',
      );
      final paths = rt1.enterOrchestratorMode(autoConfirm: true);
      await rt1.updateFrameFromCanvas(
        const SchedulerFrame(
          title: '冷启动恢复测试',
          roles: [
            OrchestratorRole(
              id: 'be',
              stage: OrchestratorRoleStage.build,
              name: '后端',
              duty: 'API 服务',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
              effort: 'high',
            ),
          ],
        ),
      );
      rt1.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          roleId: 'be',
          stage: OrchestratorRoleStage.build,
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          effort: 'high',
          sessionId: 'persisted-be-uuid',
          status: OrchestratorMemberStatus.working,
          worktreeBranch: 'orch/be',
          worktreePath: '/tmp/wt-be',
          filesOwned: ['lib/api/'],
          reviewStatus: OrchestratorReviewStatus.passed,
          fallbackCount: 1,
          hasWroteBoard: true,
          editedFilesCount: 3,
          hasUnmergedCommits: true,
        ),
      );
      await rt1.writeBoardEntry(
        authorShortName: '后端',
        section: '进度',
        content: '接口已完成',
      );

      await sessionStore.saveSnapshot('coord-cold', rt1.toV2Snapshot());
      rt1.dispose();

      // Rehydrate into a brand-new runtime instance after restart.
      final loaded = await sessionStore.loadSnapshot('coord-cold');
      expect(loaded, isNotNull);
      expect(loaded!.schedulerPath, paths.schedulerPath);
      expect(loaded.boardPath, paths.boardPath);
      expect(loaded.phase, 'running');
      expect(loaded.autoConfirm, isTrue);
      expect(loaded.boardEntryCount, 1);
      expect(loaded.nodes, hasLength(1));

      final rt2 = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-cold',
        cwd: '/tmp/cold-proj',
      );
      addTearDown(rt2.dispose);
      expect(rt2.restoreV2Snapshot(loaded), isTrue);

      expect(rt2.isV2Enabled, isTrue);
      expect(rt2.phase, OrchestratorPhase.running);
      expect(rt2.schedulerPath, paths.schedulerPath);
      expect(rt2.boardPath, paths.boardPath);
      expect(rt2.autoConfirm, isTrue);
      expect(rt2.frame?.title, '冷启动恢复测试');
      expect(rt2.boardEntryCount, 1);
      expect(rt2.nodes, hasLength(1));
      final restoredNode = rt2.nodes.single;
      expect(restoredNode.name, '后端');
      expect(restoredNode.sessionId, 'persisted-be-uuid');
      // Working nodes normalize to waiting on cold start since old process exited.
      expect(restoredNode.status, OrchestratorMemberStatus.waiting);
      expect(restoredNode.reviewStatus, OrchestratorReviewStatus.passed);
      expect(restoredNode.fallbackCount, 1);
      expect(restoredNode.hasWroteBoard, isTrue);
      expect(restoredNode.editedFilesCount, 3);
      expect(
        OrchestratorRuntimeRegistry.resolveBySession('persisted-be-uuid'),
        same(rt2),
      );
    });

    test('cold-start restore keeps exited Orchestrator mode inactive (isV2Enabled=false) while preserving historical nodes', () async {
      final sessionStore = OrchestratorSessionStore(
        storage: MemoryOrchestratorSessionStorage(),
      );
      final sf = SchedulerFile(storage: MemorySchedulerFileStorage());

      final rt1 = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-exited',
        cwd: '/tmp/exited-proj',
      );
      final paths = rt1.enterOrchestratorMode();
      await rt1.updateFrameFromCanvas(
        const SchedulerFrame(
          title: '历史任务',
          roles: [
            OrchestratorRole(
              id: 'be',
              stage: OrchestratorRoleStage.build,
              name: '后端',
              duty: 'API 服务',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );
      rt1.confirmScheduler();
      rt1.registerSpawnedNode(
        const OrchestratorNodeState(
          name: '后端',
          roleName: '后端',
          roleId: 'be',
          stage: OrchestratorRoleStage.build,
          agentId: 'codex',
          agentLabel: 'Codex',
          model: 'gpt-5.4-codex',
          sessionId: 'exited-be-uuid',
          status: OrchestratorMemberStatus.done,
        ),
      );

      // User explicitly exits Orchestrator mode before restarting the app.
      rt1.exitOrchestratorMode();
      expect(rt1.isV2Enabled, isFalse);
      expect(rt1.nodes, hasLength(1));

      await sessionStore.saveSnapshot('coord-exited', rt1.toV2Snapshot());
      rt1.dispose();

      final loaded = await sessionStore.loadSnapshot('coord-exited');
      expect(loaded, isNotNull);
      expect(loaded!.v2Enabled, isFalse);

      final rt2 = OrchestratorRuntime(
        schedulerFile: sf,
        sessionId: 'coord-exited',
        cwd: '/tmp/exited-proj',
      );
      addTearDown(rt2.dispose);
      expect(rt2.restoreV2Snapshot(loaded), isTrue);

      // Must NOT erroneously re-enter Orchestrator mode on cold start!
      expect(rt2.isV2Enabled, isFalse);
      expect(rt2.isOrchestratorEnabled, isFalse);
      expect(rt2.buildCoordinatorReminder(), isNull);
      // Historical nodes and scheduler path stay available for run dock inspection.
      expect(rt2.schedulerPath, paths.schedulerPath);
      expect(rt2.nodes, hasLength(1));
      expect(rt2.nodes.single.sessionId, 'exited-be-uuid');
    });
  });
}
