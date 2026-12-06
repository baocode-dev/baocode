// A contributed agent mode in ClaudeCodeKernel: listed beside the
// built-in modes, applied at launch — its prompt replacing or appended,
// its CLAUDE.md and tool isolation — and the process restarted with the
// conversation when the mode is picked or left.

import 'dart:async';

import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/agent_mode_contributions.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _FakeTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];
  bool closed = false;

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) => _out.add(message);

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message['type'] != 'control_request') return;
    final subtype = (message['request'] as Map)['subtype'] as String;
    push({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': message['request_id'],
        'response': switch (subtype) {
          'initialize' => <String, Object?>{
            'commands': const <Object?>[],
            'models': const [
              {'value': 'sonnet', 'displayName': 'Sonnet'},
            ],
            'current_permission_mode': 'default',
          },
          _ => const <String, Object?>{},
        },
      },
    });
  }

  @override
  void close() => closed = true;

  @override
  Future<void> get exited async {}
}

void main() {
  final descriptor = KernelDescriptor(
    id: 'claude-code',
    label: 'Claude Code',
    icon: Icons.auto_awesome_rounded,
    description: 'Test kernel',
    create: (_) => throw UnimplementedError(),
  );

  const ctfMode = AgentModeContribution(
    id: 'plugin:me.ctf/ctf',
    label: 'CTF Agent',
    icon: Icons.shield_outlined,
    description: 'CTF 渗透模式',
    prompt: '你是 CTF 专家。',
    promptMode: AgentPromptMode.append,
    source: 'me.ctf',
    folderInstructions: false,
    appliesTo: ['claude-code'],
  );

  const replaceMode = AgentModeContribution(
    id: 'plugin:me.ctf/rev',
    label: '逆向',
    icon: Icons.bug_report_outlined,
    description: '',
    prompt: '逆向分析专用提示词。',
    promptMode: AgentPromptMode.replace,
    source: 'me.ctf',
  );

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  ClaudeCodeKernel kernelWith(
    List<ClaudeLaunch> launches, {
    KernelWorkspace Function()? workspace,
    Map<String, String> settings = const {},
  }) {
    final kernel = ClaudeCodeKernel(
      descriptor,
      KernelContext(
        cwd: '/tmp/project',
        settings: settings,
        workspace: workspace == null ? null : () => workspace(),
      ),
      start: (launch) async {
        launches.add(launch);
        return _FakeTransport();
      },
    );
    addTearDown(kernel.dispose);
    return kernel;
  }

  tearDown(AgentModeContributions.reset);

  test('a contributed mode is listed beside the built-in modes', () async {
    final kernel = kernelWith([]);
    expect(
      kernel.mode.options.map((option) => option.id),
      ['agent', 'ask', 'plan'],
    );
    AgentModeContributions.register(ctfMode);
    await settle();
    expect(
      kernel.mode.options.map((option) => option.id),
      ['agent', 'ask', 'plan', 'plugin:me.ctf/ctf'],
    );
  });

  test('append mode adds its prompt after the workspace instructions',
      () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.ctf/ctf'},
      workspace: () => const KernelWorkspace(
        folders: ['/tmp/project'],
        instructions: 'WORKSPACE 提示词',
      ),
    ).send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    final launch = launches.single;
    expect(launch.instructions, 'WORKSPACE 提示词\n\n你是 CTF 专家。');
    expect(launch.ownPrompt, isFalse);
    // CLAUDE.md isolation honored.
    expect(launch.folderInstructions, isFalse);
    // append 模式的完整系统提示词仍以应用基座开头。
    expect(launch.systemPrompt, contains('WORKSPACE 提示词\n\n你是 CTF 专家。'));
    expect(launch.systemPrompt, startsWith(ClaudeLaunch.appendedSystemPrompt));
  });

  test('replace mode is the whole system prompt', () async {
    AgentModeContributions.register(replaceMode);
    final launches = <ClaudeLaunch>[];
    kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.ctf/rev'},
      workspace: () => const KernelWorkspace(
        folders: ['/tmp/project'],
        instructions: '不该出现',
      ),
    ).send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    final launch = launches.single;
    expect(launch.instructions, '逆向分析专用提示词。');
    expect(launch.ownPrompt, isTrue);
    expect(launch.systemPrompt, '逆向分析专用提示词。');
  });

  test('a stale pick in settings falls back to agent', () async {
    // Nothing registered: the kept pick matches nothing.
    final launches = <ClaudeLaunch>[];
    final kernel = kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.gone/ctf'},
    );
    expect(kernel.mode.selected, 'agent');
  });

  test('picking a contributed mode restarts on the next message', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final kernel = kernelWith(launches);
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(launches, hasLength(1));
    expect(launches.single.instructions, isNot(contains('CTF')));

    // Picking alone does not relaunch yet.
    kernel.mode.select('plugin:me.ctf/ctf');
    await settle();
    expect(kernel.mode.selected, 'plugin:me.ctf/ctf');
    expect(launches, hasLength(1));

    // The next message does, its prompt in it, the session resumed.
    kernel.send(const KernelTurn(id: 'u2', text: 'again'));
    await settle();
    expect(launches, hasLength(2));
    expect(launches.last.instructions, contains('你是 CTF 专家。'));
  });

  test('leaving a contributed mode restarts without its prompt', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final kernel = kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.ctf/ctf'},
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(launches, hasLength(1));
    expect(launches.single.instructions, contains('CTF'));

    kernel.mode.select('agent');
    await settle();
    expect(kernel.mode.selected, 'agent');
    kernel.send(const KernelTurn(id: 'u2', text: 'again'));
    await settle();
    expect(launches, hasLength(2));
    expect(launches.last.instructions ?? '', isNot(contains('CTF')));
  });

  test('unregistering the mode of a running kernel falls back to agent',
      () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final kernel = kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.ctf/ctf'},
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(kernel.mode.selected, 'plugin:me.ctf/ctf');

    // The plugin is disabled or uninstalled: the pick drops out.
    AgentModeContributions.reset();
    await settle();
    expect(kernel.mode.selected, 'agent');
    // And the process started again without the mode's prompt.
    kernel.send(const KernelTurn(id: 'u2', text: 'again'));
    await settle();
    expect(launches, hasLength(2));
    expect(launches.last.instructions ?? '', isNot(contains('CTF')));
  });

  test('native modes never require a restart', () async {
    final launches = <ClaudeLaunch>[];
    final kernel = kernelWith(launches);
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(launches, hasLength(1));
    kernel.mode.select('ask');
    await settle();
    kernel.mode.select('agent');
    await settle();
    // ask/agent 切换不重启进程。
    expect(launches, hasLength(1));
  });
}
