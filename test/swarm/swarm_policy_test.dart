import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/models/magpie.dart';
import 'package:baocode/swarm/swarm_policy.dart';
import 'package:baocode/swarm/swarm_texts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  /// Of magpie's providers.json: one the user made of models not for workers
  /// under a name that says nothing of it, one inside another, and one magpie
  /// found.
  final groups = Magpie.groupsOf({
    'providers': [
      {'id': 'openai', 'key': 'secret'},
    ],
    'groups': [
      {
        'id': 'fallback',
        'members': ['openai/gpt-6-astra', 'other/claude-opus-5.5'],
      },
      {
        'id': 'deepseekv4.1-flash',
        'members': ['work/deepseek-v4.1-flash', 'api/deepseek-v4.1'],
      },
      {
        'id': 'subagent',
        'members': ['work/kimi-k3.2-flash', 'group/fallback'],
      },
      {
        'id': 'loop',
        'members': ['group/loop', 'x/glm-5'],
      },
      {'id': 'auto-glm-5'},
    ],
  });

  String? refused(String id, String label) => const SwarmPolicy().refuses(
    KernelOption(id, label, Icons.abc, ''),
    groups,
  );

  test('opus, gpt, neon and carbon are not for workers, whoever serves '
      'them; the rest are', () {
    for (final (id, label) in [
      ('@magpie/claude/claude-opus-5-6', 'Claude Opus 5.6 · Claude'),
      ('opus[1m]', 'Opus 5.5 (1M context)'),
      ('@magpie/relay/gpt-6.2-sol', 'GPT-6.2 Sol · Relay'),
      ('@magpie/chat/gpt-6.3-astra', 'GPT-6.3 Astra · Chat'),
      ('@plugin:codex/openai/gpt-6.3-astra', 'GPT-6.3 Astra · OpenAI'),
      ('@plugin:opencode/google/gemini-4-carbon', 'Gemini 4 Carbon'),
      ('@plugin:opencode/google/gemini-4-neon', 'Gemini 4 Neon'),
      // Named for it by the user alone.
      ('@magpie/x/m1', 'My GPT'),
    ]) {
      expect(refused(id, label), contains('not for workers'), reason: id);
    }
    for (final (id, label) in [
      ('@magpie/claude/claude-fable-5-2', 'Claude Fable 5.2 · Claude'),
      ('@magpie/claude/claude-sonnet-5-6', 'Claude Sonnet 5.6 · Claude'),
      ('@magpie/work/cn:deepseek-v4.1-flash', 'Deepseek-V4.1-Flash'),
      ('@plugin:codex/work/kimi-k3.2-flash', 'Kimi K3.2 Flash'),
      ('@plugin:opencode/google/gemini-4-hydrogen', 'Hydrogen'),
      ('@plugin:opencode/opencode/big-pickle', 'OpenCode / Big Pickle'),
      ('sonnet', 'Sonnet 5'),
    ]) {
      expect(refused(id, label), isNull, reason: id);
    }
  });

  test('a routing group is as good as what it picks from', () {
    String? group(String id, [String owner = '@magpie/']) =>
        refused('$owner$id', 'A group');
    expect(group('group/deepseekv4.1-flash'), isNull);
    expect(group('group/deepseekv4.1-flash', '@plugin:codex/'), isNull);
    expect(
      group('group/fallback'),
      'A group is not for workers: it may use openai/gpt-6-astra.',
    );
    // In a group inside it.
    expect(group('group/subagent'), contains('openai/gpt-6-astra'));
    expect(group('group/loop'), isNull);
    // One magpie found is named for its model; one gone is not known.
    expect(group('auto/glm-5'), isNull);
    expect(group('group/auto-glm-5'), isNull);
    expect(group('group/gone'), contains('is not known'));
  });

  test('a name set to another model is as good as that one', () {
    String? alias(String standsFor) => const SwarmPolicy().refuses(
      KernelOption('haiku', 'Haiku', Icons.abc, '', standsFor: standsFor),
      groups,
    );
    expect(alias('claude-haiku-5-5'), isNull);
    expect(alias('group/deepseekv4.1-flash'), isNull);
    expect(alias('openai/gpt-6.2-sol'), contains('"gpt" models are not'));
    expect(alias('group/fallback'), contains('may use openai/gpt-6-astra'));
  });

  test('one that does not say which model it is, is not for workers', () {
    expect(refused('@plugin:gemini/default', 'Gemini CLI'), contains('which'));
    expect(refused('default', 'Default'), contains('which model'));
  });

  test('a model is found by its id, its label, or its id without who serves '
      'it; one there is none of is refused by its name all the same', () {
    const pickle = KernelOption(
      '@plugin:opencode/opencode/big-pickle',
      'OpenCode / Big Pickle',
      Icons.abc,
      '',
    );
    const sonnet = KernelOption('sonnet', 'Sonnet', Icons.abc, '');
    KernelOption? named(String name) =>
        SwarmPolicy.named(name, const [sonnet, pickle]);
    expect(named(pickle.id), pickle);
    expect(named('opencode / big pickle'), pickle);
    expect(named('opencode/Big-Pickle'), pickle);
    expect(named('big-pickle'), pickle);
    expect(named('pickle'), isNull);
    expect(
      const SwarmPolicy().refusesName('codex/GPT-6.3 Astra'),
      'codex/GPT-6.3 Astra is not for workers ("gpt" models are not).',
    );
    expect(const SwarmPolicy().refusesName('nonsense'), isNull);
  });

  test('older catalogs cannot replace the roster and board instructions', () {
    expect(SwarmPolicy.api, 3);
    for (final api in [1, 2]) {
      final policy = SwarmPolicy.of({
        'api': api,
        'coordinator': ['add'],
        'worker': ['legacy'],
        'workerTools': ['Read'],
      });
      expect(policy.coordinator, contains('action:"propose"'));
      expect(policy.worker, contains('@user'));
      expect(policy.workerTools, contains('Skill'));
    }
  });

  test('the catalog has the last word, where it is for this engine', () {
    const own = SwarmPolicy();
    SwarmPolicy of(Map<String, Object?> feature) => SwarmPolicy.of(feature);
    final theirs = of({
      'api': SwarmPolicy.api,
      'denyModels': ['kimi'],
      'workerTools': ['Read'],
      'coordinator': ['# Lead', '', 'Go.'],
      'worker': ['You are {name}.'],
    });
    expect(theirs.workerTools, ['Read']);
    expect(theirs.denyModels, ['kimi']);
    expect(theirs.coordinator, '# Lead\n\nGo.');
    expect(theirs.worker, 'You are {name}.');
    // For another engine, or none: the app's own.
    for (final feature in [
      null,
      const <String, Object?>{
        'denyModels': ['kimi'],
      },
      const <String, Object?>{
        'api': SwarmPolicy.api - 1,
        'denyModels': ['kimi'],
      },
    ]) {
      expect(SwarmPolicy.of(feature).denyModels, own.denyModels);
    }
    // What is wrong in it, too: never no rule at all.
    final wrong = of({
      'api': SwarmPolicy.api,
      'denyModels': <Object?>[],
      'worker': [1],
    });
    expect(wrong.denyModels, own.denyModels);
    expect(wrong.worker, own.worker);
  });

  test('the texts name who is who, and leave nothing to fill in', () {
    final worker = SwarmTexts.workerFor(
      SwarmTexts.worker,
      name: 'lexer',
      boss: 'parser',
      folder: '/tmp/copy',
      branch: 'swarm/ab-lexer',
    );
    expect(worker, contains('You are @lexer'));
    expect(worker, contains('@parser gave you your part'));
    expect(worker, contains('/tmp/copy, on the branch swarm/ab-lexer'));
    expect(worker, isNot(matches(RegExp(r'\{\w+\}'))));
    final without = SwarmTexts.workerFor(
      SwarmTexts.worker,
      name: 'lexer',
      boss: 'coordinator',
    );
    expect(without, isNot(contains('working copy')));
    // Only the user starts one.
    final skill = SwarmTexts.skill(SwarmTexts.coordinator);
    expect(skill, startsWith('---\nname: swarm\n'));
    expect(skill, contains('\ndisable-model-invocation: true\n'));
    expect(skill, contains(r'$ARGUMENTS'));
  });
}
