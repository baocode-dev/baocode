import 'package:bao_remote/acp.dart' as acp;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Antigravity swarm coordinator policy', () {
    test('is stable, bounded and truthful about cached facts', () {
      final quota = acp.AgyQuota(
        groups: [
          acp.AgyQuotaGroup(
            name: 'Gemini Models',
            buckets: [
              for (var i = 0; i < 12; i++)
                acp.AgyQuotaBucket(
                  id: 'bucket-$i',
                  window: '5h',
                  name: 'Five hours',
                  remainingFraction: 0.75,
                ),
            ],
          ),
          acp.AgyQuotaGroup(
            name: 'Claude Models',
            buckets: [
              acp.AgyQuotaBucket(
                id: 'weekly',
                window: 'weekly',
                name: 'Week',
                remainingFraction: 0.1,
              ),
            ],
          ),
        ],
        fetchedAt: DateTime.utc(2026, 12, 8),
      );
      final facts = acp.AgySwarmPolicyFacts(
        model: 'gemini-3.8-flash',
        permissionMode: 'plan',
        effort: 'high',
        userModelConstraint: 'claude-sonnet-5',
        availableModels: [for (var i = 0; i < 20; i++) 'model-$i'],
        quota: quota,
      );
      final first = acp.agySwarmPolicyPrompt(facts);
      final second = acp.agySwarmPolicyPrompt(facts);

      expect(first, second);
      expect(first, contains('<baocode_swarm_policy>'));
      expect(first, contains('user_model_constraint: claude-sonnet-5'));
      // Written as an instruction, not an applied setting or provider key.
      expect(first, contains('native swarm models is authoritative'));
      expect(first, contains('no default narrator'));
      expect(first, contains('never report'));
      expect(first.toLowerCase(), isNot(contains('cache key')));
      expect(first, isNot(contains('cache hit')));
      expect(first.split('\n').length, lessThan(150));
      expect(first, contains('model-0'));
      // Sorted lexicographically; the first eight include model-15 but no
      // model-16 or later. The important assertion is the bounded eight.
      expect(first, contains('model-15'));
      expect(first, isNot(contains('model-16')));
      expect(first, contains('Gemini Models/bucket-0 75% remaining'));
      expect(first, isNot(contains('bucket-3')));
      expect(first, contains('Claude Models/weekly 10% remaining'));
    });

    test('extracts only an explicit user model constraint', () {
      expect(
        acp.extractSwarmModelConstraint('review the parser model=opus-5-high'),
        'opus-5-high',
      );
      expect(
        acp.extractSwarmModelConstraint('Use model gemini-3.8-flash for docs'),
        'gemini-3.8-flash',
      );
      expect(
        acp.extractSwarmModelConstraint('audit the model choices'),
        isNull,
      );
      expect(acp.extractSwarmModelConstraint('model=${'x' * 100}'), isNull);
    });
  });
}
