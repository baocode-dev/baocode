import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/swarm/swarm_policy.dart';
import 'package:baocode/swarm/swarm_texts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a broad SDK lookup is redirected to the project', () {
    for (final command in [
      r'find /opt/homebrew /usr/local "$HOME" -maxdepth 6 -path "*/lib/convert/utf.dart"',
      'cd . && /usr/bin/find ~ -name dart',
      r'find ${HOME}/ -type d',
      'find /Users/test -maxdepth 4',
    ]) {
      expect(SwarmPolicy.refuseHomeScan(command), contains('command -v'));
    }
    for (final command in [
      'find . -name dart',
      r'find "$HOME/.pub-cache" -name dart',
      'find /Users/test/project -name dart',
      'find ~/src -name dart',
      'echo "find ~"',
      'command -v dart',
    ]) {
      expect(SwarmPolicy.refuseHomeScan(command), isNull);
    }
  });

  test('real models, aliases, routing groups and plugin defaults can all be selected', () {
    const models = [
      KernelOption(
        'claudecode/claude-opus-5-6',
        'Claude Opus 5.6',
        Icons.abc,
        '',
      ),
      KernelOption('openai/gpt-6.3-astra', 'GPT-6.3 Astra', Icons.abc, ''),
      KernelOption('freecode/gemini-neon', 'Gemini Helium', Icons.abc, ''),
      KernelOption('carbon', 'Carbon', Icons.abc, ''),
      KernelOption(
        'haiku',
        'Haiku',
        Icons.abc,
        '',
        standsFor: 'openai/gpt-6.3-astra',
      ),
      KernelOption('group/fallback', 'Routing group', Icons.abc, ''),
      KernelOption('@plugin:gemini/default', 'Default', Icons.abc, ''),
    ];
    for (final model in models) {
      expect(SwarmPolicy.named(model.id, models), same(model));
      expect(SwarmPolicy.named(model.label, models), same(model));
    }
  });

  test('models resolve by id, label, or id without the provider', () {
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
  });

  test('older catalogs cannot replace the roster and board instructions', () {
    expect(SwarmPolicy.api, 5);
    for (final api in [1, 2, 3, 4]) {
      final policy = SwarmPolicy.of({
        'api': api,
        'coordinator': ['add'],
        'worker': ['legacy'],
        'workerTools': ['Read'],
      });
      expect(policy.coordinator, contains('action:"propose"'));
      expect(policy.worker, contains('@user'));
      expect(policy.coordinator, contains('any available model'));
      expect(policy.coordinator, contains('swarm_monitor'));
      expect(policy.coordinator, contains('swarm_narrator'));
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
    expect(
      of({
        'api': SwarmPolicy.api,
        'workerTools': ['Read', 'Agent', 'Task', 'Skill'],
      }).workerTools,
      ['Read', 'Skill'],
    );
    expect(theirs.coordinator, '# Lead\n\nGo.');
    expect(theirs.worker, 'You are {name}.');
    // For another engine, or none: the app's own.
    for (final feature in [
      null,
      const <String, Object?>{
        'workerTools': ['Read'],
      },
      const <String, Object?>{
        'api': SwarmPolicy.api - 1,
        'workerTools': ['Read'],
      },
    ]) {
      expect(SwarmPolicy.of(feature).workerTools, own.workerTools);
    }
    // What is wrong in it, too: never no rule at all.
    final wrong = of({
      'api': SwarmPolicy.api,
      'workerTools': <Object?>[],
      'worker': [1],
    });
    expect(wrong.workerTools, own.workerTools);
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
