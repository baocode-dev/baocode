import 'package:baocode/l10n/l10n.dart';
import 'package:baocode/orchestrator/orchestrator_events.dart';
import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/ui/orchestrator_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _testAgents = <OrchestratorAgentOption>[
  OrchestratorAgentOption(
    id: 'claude-code',
    label: 'Claude Code',
    models: [
      OrchestratorModelOption(id: 'claude-opus-4-6', label: 'claude-opus-4-6'),
      OrchestratorModelOption(
        id: 'claude-sonnet-4-6',
        label: 'claude-sonnet-4-6',
      ),
    ],
  ),
  OrchestratorAgentOption(
    id: 'codex',
    label: 'Codex',
    models: [
      OrchestratorModelOption(id: 'gpt-5.4-codex', label: 'gpt-5.4-codex'),
      OrchestratorModelOption(id: 'gpt-5.4-mini', label: 'gpt-5.4-mini'),
    ],
  ),
  OrchestratorAgentOption(
    id: 'antigravity',
    label: 'Antigravity',
    models: [
      OrchestratorModelOption(
        id: 'gemini-4-neon-high',
        label: 'gemini-4-neon-high',
      ),
      OrchestratorModelOption(
        id: 'gemini-4-hydrogen',
        label: 'gemini-4-hydrogen',
      ),
    ],
  ),
];

OrchestratorMode _sampleMode() => const OrchestratorMode(
  id: 'fullstack-team',
  name: '全栈稳健队',
  description: 'Claude 前端界面 · Codex 后端接口 · Antigravity 审查验收',
  leader: OrchestratorLeader(
    strategy: OrchestratorLeaderStrategy.inherit,
    agentId: 'claude-code',
    agentLabel: 'Claude Code',
    model: 'claude-opus-4-6',
  ),
  roles: [
    OrchestratorRole(
      id: 'fe',
      stage: OrchestratorRoleStage.build,
      name: '前端界面',
      duty: 'Flutter 页面与状态交互',
      agentId: 'claude-code',
      agentLabel: 'Claude Code',
      model: 'claude-sonnet-4-6',
      countPolicy: OrchestratorCountPolicy.upToTwo,
      permission: OrchestratorRolePermission.write,
    ),
    OrchestratorRole(
      id: 'be',
      stage: OrchestratorRoleStage.build,
      name: '后端接口',
      duty: '接口逻辑、频控与单测',
      agentId: 'codex',
      agentLabel: 'Codex',
      model: 'gpt-5.4-codex',
      countPolicy: OrchestratorCountPolicy.upToTwo,
      permission: OrchestratorRolePermission.write,
    ),
    OrchestratorRole(
      id: 'rev',
      stage: OrchestratorRoleStage.verify,
      name: '审查验收',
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

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SizedBox(width: 720, child: child),
        ),
      ),
    );

void main() {
  testWidgets('design greeting renders available agent count and triggers intent chips', (
    tester,
  ) async {
    String? picked;
    final greeting = OrchestratorDesignGreetingItem(
      id: 'g1',
      timestamp: DateTime(2026, 12, 24, 15, 10),
      message: '已识别本机可用的 Agent，告诉我你平时怎么分工：',
      availableAgents: _testAgents,
      quickIntents: const [
        '写 Flutter 和后端接口，Claude 写 UI、Codex 写后端',
        '极限省钱重构：便宜模型并行改文件',
      ],
    );

    await tester.pumpWidget(
      _wrap(
        OrchestratorDesignGreetingCard(
          item: greeting,
          onPickIntent: (intent) => picked = intent,
        ),
      ),
    );

    expect(find.text('编排助手'), findsOneWidget);
    expect(find.text('已识别本机 3 个 Agent'), findsOneWidget);
    await tester.tap(find.text('极限省钱重构：便宜模型并行改文件'));
    expect(picked, '极限省钱重构：便宜模型并行改文件');
  });

  testWidgets('blueprint card supports inline mode rename, node editing, and role removal', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var draft = OrchestratorDraft(
      mode: _sampleMode(),
      availableAgents: _testAgents,
    );

    late StateSetter rebuild;
    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return OrchestratorBlueprintCard(
              draft: draft,
              commentary: '已按你的习惯搭好方案：',
              onUpdateDraft: (updated) {
                setState(() => draft = draft.copyWith(mode: updated));
              },
            );
          },
        ),
      ),
    );

    // Inline mode rename
    await tester.enterText(
      find.byKey(const ValueKey('blueprint-name-field')),
      '移动端极速队',
    );
    await tester.pump();
    expect(draft.mode.name, '移动端极速队');

    // Tap leader node -> inline tweak bar appears (no modal dialog)
    await tester.tap(find.byKey(const ValueKey('blueprint-node-leader')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('blueprint-tweak-leader')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    // Switch leader strategy from inherit -> fixed
    await tester.tap(find.byKey(const ValueKey('tweak-leader-strategy')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('固定 Agent 与模型').last);
    await tester.pumpAndSettle();
    expect(draft.mode.leader.strategy, OrchestratorLeaderStrategy.fixed);

    // Tap build role node 'fe' -> switches inline tweak bar to that role
    await tester.tap(find.byKey(const ValueKey('blueprint-node-fe')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('blueprint-tweak-fe')), findsOneWidget);

    // Switch Agent of 'fe' from Claude Code -> Codex (auto-updates model)
    await tester.tap(find.byKey(const ValueKey('tweak-role-agent-fe')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Codex').last);
    await tester.pumpAndSettle();
    final updatedFe = draft.mode.roles.firstWhere((r) => r.id == 'fe');
    expect(updatedFe.agentId, 'codex');
    expect(updatedFe.model, 'gpt-5.4-codex');

    // Switch count policy & permission inline
    await tester.tap(find.byKey(const ValueKey('tweak-role-count-fe')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按需最多 4 人').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tweak-role-perm-fe')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只写 test/').last);
    await tester.pumpAndSettle();

    final tweakedFe = draft.mode.roles.firstWhere((r) => r.id == 'fe');
    expect(tweakedFe.countPolicy, OrchestratorCountPolicy.upToFour);
    expect(tweakedFe.permission, OrchestratorRolePermission.testOnly);

    // Remove role 'fe'
    await tester.tap(find.byKey(const ValueKey('tweak-remove-fe')));
    await tester.pumpAndSettle();
    expect(draft.mode.roles.any((r) => r.id == 'fe'), isFalse);
    expect(draft.mode.roles.length, 2);

    // Guard removing last remaining role
    rebuild(() {
      draft = draft.copyWith(
        mode: draft.mode.copyWith(roles: [draft.mode.roles.first]),
      );
    });
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('blueprint-node-${draft.mode.roles.first.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('tweak-remove-${draft.mode.roles.first.id}')));
    await tester.pump();
    expect(draft.mode.roles.length, 1);
    expect(find.text('至少保留一个队员角色'), findsOneWidget);
  });

  testWidgets('blueprint card toggles rule pills, adds role inline without canned chips, and transitions save CTA', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var draft = OrchestratorDraft(
      mode: _sampleMode(),
      availableAgents: _testAgents,
    );
    String? startedModeId;

    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => OrchestratorBlueprintCard(
            draft: draft,
            onUpdateDraft: (updated) {
              setState(() => draft = draft.copyWith(mode: updated));
            },
            onSaveDraft: () {
              setState(() => draft = draft.copyWith(isSaved: true));
            },
            onUseSavedMode: (id) => startedModeId = id,
          ),
        ),
      ),
    );

    // No hardcoded canned refinement chips.
    expect(find.text('+ 加测试角色'), findsNothing);
    expect(find.text('审查换 Opus'), findsNothing);
    expect(find.text('换省钱模型'), findsNothing);

    // Toggle all rule pills
    await tester.tap(find.byKey(const ValueKey('rule-pill-reviewGate')));
    await tester.pump();
    expect(draft.mode.rules.reviewGate, isFalse);

    await tester.tap(find.byKey(const ValueKey('rule-pill-isolateBranch')));
    await tester.pump();
    expect(draft.mode.rules.isolateBranch, isFalse);

    await tester.tap(find.byKey(const ValueKey('rule-pill-autoFallback')));
    await tester.pump();
    expect(draft.mode.rules.autoFallback, isFalse);

    // Cycle maxRejects: 3 -> 4 -> 5 -> 1
    await tester.tap(find.byKey(const ValueKey('rule-pill-maxRejects')));
    await tester.pump();
    expect(draft.mode.rules.maxRejects, 4);
    await tester.tap(find.byKey(const ValueKey('rule-pill-maxRejects')));
    await tester.pump();
    expect(draft.mode.rules.maxRejects, 5);
    await tester.tap(find.byKey(const ValueKey('rule-pill-maxRejects')));
    await tester.pump();
    expect(draft.mode.rules.maxRejects, 1);

    // Deterministic "+ 添加角色" adds a role and opens its inline tweak bar.
    expect(draft.mode.roles.length, 3);
    await tester.tap(find.byKey(const ValueKey('blueprint-add-role-btn')));
    await tester.pumpAndSettle();
    expect(draft.mode.roles.length, 4);
    final addedRole = draft.mode.roles.last;
    expect(addedRole.agentId, 'claude-code');
    expect(
      find.byKey(ValueKey('blueprint-tweak-${addedRole.id}')),
      findsOneWidget,
    );

    // Inline role rename & stage switch (执行 -> 审查).
    await tester.enterText(
      find.byKey(ValueKey('tweak-role-name-${addedRole.id}')),
      '安全审计',
    );
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('tweak-role-stage-${addedRole.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('审查').last);
    await tester.pumpAndSettle();
    expect(draft.mode.roles.last.name, '安全审计');
    expect(draft.mode.roles.last.stage, OrchestratorRoleStage.verify);

    // Save button -> becomes "立即用此模式开工 →"
    expect(find.text('草稿'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('blueprint-save-btn')));
    await tester.pump();

    expect(find.text('已保存进菜单'), findsOneWidget);
    expect(find.byKey(const ValueKey('blueprint-use-saved-btn')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('blueprint-use-saved-btn')));
    expect(startedModeId, 'fullstack-team');
  });

  testWidgets('blueprint card renders cleanly in light theme', (tester) async {
    final draft = OrchestratorDraft(
      mode: _sampleMode(),
      availableAgents: _testAgents,
    );
    await tester.pumpWidget(
      _wrap(
        OrchestratorBlueprintCard(draft: draft),
        brightness: Brightness.light,
      ),
    );
    expect(find.text('全栈稳健队'), findsOneWidget);
    expect(find.text('指挥官'), findsOneWidget);
    expect(find.text('保存为模式'), findsOneWidget);
  });

  testWidgets('blueprint inline tweak handles empty-model ACP plugins and duplicate ids safely', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const agentsWithDuplicatesAndEmptyPlugin = <OrchestratorAgentOption>[
      OrchestratorAgentOption(
        id: 'acp-local',
        label: 'Local ACP',
        models: [],
        source: 'plugin',
      ),
      // Duplicate agent id should be deduplicated cleanly
      OrchestratorAgentOption(
        id: 'acp-local',
        label: 'Local ACP Duplicate',
        models: [],
        source: 'plugin',
      ),
      OrchestratorAgentOption(
        id: 'claude-code',
        label: 'Claude Code',
        models: [
          OrchestratorModelOption(id: 'claude-opus-4-6', label: 'claude-opus-4-6'),
          // Duplicate model id should be deduplicated cleanly
          OrchestratorModelOption(id: 'claude-opus-4-6', label: 'claude-opus-4-6'),
          OrchestratorModelOption(
            id: 'claude-sonnet-4-6',
            label: 'claude-sonnet-4-6',
          ),
        ],
      ),
    ];

    var draft = const OrchestratorDraft(
      mode: OrchestratorMode(
        id: 'acp-mode',
        name: '本地插件队',
        description: 'Local ACP 执行',
        leader: OrchestratorLeader(
          strategy: OrchestratorLeaderStrategy.fixed,
          agentId: 'acp-local',
          agentLabel: 'Local ACP',
          model: '',
        ),
        roles: [
          OrchestratorRole(
            id: 'r1',
            stage: OrchestratorRoleStage.build,
            name: '插件执行',
            duty: '运行本地 ACP 任务',
            agentId: 'acp-local',
            agentLabel: 'Local ACP',
            model: '',
          ),
        ],
      ),
      availableAgents: agentsWithDuplicatesAndEmptyPlugin,
    );

    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => OrchestratorBlueprintCard(
            draft: draft,
            onUpdateDraft: (updated) {
              setState(() => draft = draft.copyWith(mode: updated));
            },
          ),
        ),
      ),
    );

    // Open leader tweak with empty models list -> native IdeMenu trigger, disabled safely
    expect(find.byType(DropdownButton<String>), findsNothing);
    await tester.tap(find.byKey(const ValueKey('blueprint-node-leader')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('blueprint-tweak-leader')), findsOneWidget);
    final leaderModelTrigger = tester.widget<GestureDetector>(
      find.byKey(const ValueKey('tweak-leader-model')),
    );
    expect(leaderModelTrigger.onTap, isNull);

    // Open role tweak with empty models list -> disabled safely, no crash
    await tester.tap(find.byKey(const ValueKey('blueprint-node-r1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('blueprint-tweak-r1')), findsOneWidget);
    final roleModelTrigger = tester.widget<GestureDetector>(
      find.byKey(const ValueKey('tweak-role-model-r1')),
    );
    expect(roleModelTrigger.onTap, isNull);
    expect(find.text('默认模型'), findsOneWidget);

    // Switch role to Claude Code (with duplicate model ids) -> populates & enables native IdeMenu
    await tester.tap(find.byKey(const ValueKey('tweak-role-agent-r1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude Code').last);
    await tester.pumpAndSettle();
    expect(draft.mode.roles.single.agentId, 'claude-code');
    expect(draft.mode.roles.single.model, 'claude-opus-4-6');

    final enabledModelTrigger = tester.widget<GestureDetector>(
      find.byKey(const ValueKey('tweak-role-model-r1')),
    );
    expect(enabledModelTrigger.onTap, isNotNull);

    // Open native IdeMenu for model selection and verify deduplicated models.
    await tester.tap(find.byKey(const ValueKey('tweak-role-model-r1')));
    await tester.pumpAndSettle();
    expect(find.text('claude-sonnet-4-6'), findsOneWidget);
    await tester.tap(find.text('claude-sonnet-4-6'));
    await tester.pumpAndSettle();
    expect(draft.mode.roles.single.model, 'claude-sonnet-4-6');

    // Switch back to Local ACP (empty models) -> clears stale model safely
    await tester.tap(find.byKey(const ValueKey('tweak-role-agent-r1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local ACP').last);
    await tester.pumpAndSettle();
    expect(draft.mode.roles.single.agentId, 'acp-local');
    expect(draft.mode.roles.single.model, '');
    expect(tester.takeException(), isNull);
  });
}
