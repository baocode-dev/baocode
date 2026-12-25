import 'dart:io';

import 'package:baocode/orchestrator/orchestrator_mode.dart';
import 'package:baocode/orchestrator/orchestrator_skill.dart';
import 'package:baocode/orchestrator/orchestrator_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('OrchestratorStore', () {
    test('pre-seeds built-in 自定义编排器 and 写测分离 defaults', () {
      final store = OrchestratorStore(storage: MemoryOrchestratorModeStorage());

      expect(store.modes.length, 2);
      final customDefault = store.byId(OrchestratorStore.customDefaultId);
      final codeAndTest = store.byId(OrchestratorStore.codeAndTestId);

      expect(customDefault, isNotNull);
      expect(customDefault!.name, '自定义编排器');
      expect(customDefault.builtIn, isTrue);
      expect(customDefault.buildRoles.length, 1);
      expect(customDefault.verifyRoles.length, 1);
      expect(customDefault.roles.first.agentId, 'codex');
      expect(customDefault.roles.last.permission, OrchestratorRolePermission.readOnly);
      expect(customDefault.rules.reviewGate, isTrue);
      expect(customDefault.rules.isolateBranch, isTrue);
      expect(customDefault.rules.autoFallback, isTrue);
      expect(customDefault.rules.maxRejects, 3);

      expect(codeAndTest, isNotNull);
      expect(codeAndTest!.name, '写测分离');
      expect(codeAndTest.builtIn, isTrue);
      expect(codeAndTest.roles.last.permission, OrchestratorRolePermission.testOnly);
      expect(codeAndTest.rules.isolateBranch, isFalse);
      expect(codeAndTest.rules.maxRejects, 2);
    });

    test('persists create, update, and delete atomically to JSON file', () async {
      final tempDir = await Directory.systemTemp.createTemp('orch-store-test-');
      addTearDown(() => tempDir.delete(recursive: true));
      final filePath = p.join(tempDir.path, 'orchestrator_modes.json');

      final store = OrchestratorStore.atPath(filePath);
      var notifications = 0;
      store.addListener(() => notifications++);

      await store.load();
      expect(store.loaded, isTrue);
      expect(notifications, 1);

      const created = OrchestratorMode(
        id: 'fullstack-team',
        name: '全栈稳健队',
        description: '',
        leader: OrchestratorLeader(
          strategy: OrchestratorLeaderStrategy.fixed,
          agentId: 'claude-code',
          agentLabel: 'Claude Code',
          model: 'claude-opus-4-6',
        ),
        roles: [
          OrchestratorRole(
            id: 'fe',
            stage: OrchestratorRoleStage.build,
            name: '前端界面',
            duty: 'Flutter UI 与交互',
            agentId: 'claude-code',
            agentLabel: 'Claude Code',
            model: 'claude-sonnet-4-6',
            countPolicy: OrchestratorCountPolicy.upToTwo,
            permission: OrchestratorRolePermission.write,
            fallback: OrchestratorFallback(
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ),
          OrchestratorRole(
            id: 'rev',
            stage: OrchestratorRoleStage.verify,
            name: '审查验收',
            duty: '只读审查与测试',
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
          maxRejects: 4,
        ),
      );

      final saved = await store.save(created);
      expect(saved.description, 'Claude 前端界面 · Antigravity 审查验收');
      expect(File(filePath).existsSync(), isTrue);

      // Reload from disk in a fresh store instance.
      final reloaded = OrchestratorStore.atPath(filePath);
      await reloaded.load();
      expect(reloaded.modes.length, 3);
      final roundTripped = reloaded.byId('fullstack-team');
      expect(roundTripped, isNotNull);
      expect(roundTripped!.name, '全栈稳健队');
      expect(roundTripped.leader.strategy, OrchestratorLeaderStrategy.fixed);
      expect(roundTripped.roles.length, 2);
      expect(roundTripped.roles.first.fallback?.displayLabel, 'Codex / gpt-5.4-codex');
      expect(roundTripped.rules.maxRejects, 4);

      // Update in place.
      await reloaded.save(roundTripped.copyWith(name: '全栈稳健队 v2'));
      expect(reloaded.modes.length, 3);
      expect(reloaded.byId('fullstack-team')?.name, '全栈稳健队 v2');

      // Delete and verify persistence.
      final deleted = await reloaded.delete('fullstack-team');
      expect(deleted, isTrue);
      expect(await reloaded.delete('does-not-exist'), isFalse);

      final afterDelete = OrchestratorStore.atPath(filePath);
      await afterDelete.load();
      expect(afterDelete.byId('fullstack-team'), isNull);
      expect(afterDelete.modes.length, 2);

      // Deleting all remaining modes (including built-ins) persists empty list
      // and does not resurrect defaults on reload.
      await afterDelete.delete(OrchestratorStore.customDefaultId);
      await afterDelete.delete(OrchestratorStore.codeAndTestId);
      expect(afterDelete.modes, isEmpty);

      final emptyReloaded = OrchestratorStore.atPath(filePath);
      await emptyReloaded.load();
      expect(emptyReloaded.modes, isEmpty);
    });

    test('gracefully falls back to defaults on malformed JSON', () async {
      final storage = MemoryOrchestratorModeStorage('{not-valid-json');
      final store = OrchestratorStore(storage: storage);

      await store.load();
      expect(store.loaded, isTrue);
      expect(store.modes.length, 2);
      expect(store.byId(OrchestratorStore.customDefaultId), isNotNull);
    });

    test('resetDefaults restores built-ins while keeping custom modes', () async {
      final storage = MemoryOrchestratorModeStorage();
      final store = OrchestratorStore(storage: storage);

      await store.save(
        const OrchestratorMode(
          id: 'my-custom',
          name: '我的模式',
          description: 'Custom',
          roles: [
            OrchestratorRole(
              id: 'r1',
              stage: OrchestratorRoleStage.build,
              name: '执行',
              duty: '写代码',
              agentId: 'codex',
              agentLabel: 'Codex',
              model: 'gpt-5.4-codex',
            ),
          ],
        ),
      );
      await store.delete(OrchestratorStore.customDefaultId);
      expect(store.byId(OrchestratorStore.customDefaultId), isNull);

      await store.resetDefaults();
      expect(store.byId(OrchestratorStore.customDefaultId), isNotNull);
      expect(store.byId(OrchestratorStore.codeAndTestId), isNotNull);
      expect(store.byId('my-custom'), isNotNull);
    });

    test('OrchestratorRole.fromJson accepts count, countPolicy, and count_policy; skill matches schema', () {
      expect(
        OrchestratorRole.fromJson({
          'name': 'A',
          'agent': 'Codex',
          'model': 'gpt-5.4-codex',
          'count': 'up_to_2',
        }).countPolicy,
        OrchestratorCountPolicy.upToTwo,
      );
      expect(
        OrchestratorRole.fromJson({
          'name': 'B',
          'agent': 'Codex',
          'model': 'gpt-5.4-codex',
          'countPolicy': 'up_to_3',
        }).countPolicy,
        OrchestratorCountPolicy.upToThree,
      );
      expect(
        OrchestratorRole.fromJson({
          'name': 'C',
          'agent': 'Codex',
          'model': 'gpt-5.4-codex',
          'count_policy': 'up_to_4',
        }).countPolicy,
        OrchestratorCountPolicy.upToFour,
      );
      expect(OrchestratorSkill.text(), isNot(contains('count_policy')));
      expect(OrchestratorSkill.text(), contains('`count`'));
    });
  });
}
