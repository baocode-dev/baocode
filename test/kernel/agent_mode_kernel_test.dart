// 插件模式只在安全的 turn 边界更换启动配置；权限仍由用户决定。
// Fake transport 保留真实的 initialize、排队、result 和 idle 事件顺序。

import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/agent_mode_contributions.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _FakeTransport implements ClaudeCodeTransport {
  final StreamController<Map<String, Object?>> _out =
      StreamController.broadcast();
  final List<Map<String, Object?>> written = [];
  final Completer<void> _exited = Completer<void>();
  final List<String> _waiting = [];
  String? _active;
  bool closed = false;

  List<String> get users => [
    for (final message in written)
      if (message['type'] == 'user') message['uuid'] as String,
  ];

  List<String> get permissionChanges => [
    for (final message in written)
      if (message['type'] == 'control_request' &&
          (message['request'] as Map)['subtype'] == 'set_permission_mode')
        (message['request'] as Map)['mode'] as String,
  ];

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  void push(Map<String, Object?> message) => _out.add(message);

  @override
  void write(Map<String, Object?> message) {
    if (closed) throw StateError('write after close');
    written.add(message);
    if (message['type'] == 'user') {
      final id = message['uuid'] as String;
      if (_active == null) {
        _begin(id);
      } else {
        _waiting.add(id);
      }
      return;
    }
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

  void _begin(String id) {
    _active = id;
    push({'type': 'command_lifecycle', 'command_uuid': id, 'state': 'started'});
    push({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'busy',
    });
  }

  void idle() => push({
    'type': 'system',
    'subtype': 'session_state_changed',
    'state': 'idle',
  });

  void wake(String id) {
    _active = id;
    push({
      'type': 'system',
      'subtype': 'session_state_changed',
      'state': 'busy',
    });
    push({
      'type': 'system',
      'subtype': 'status',
      'status': 'requesting',
      'uuid': id,
    });
  }

  void reportMode(String mode) =>
      push({'type': 'system', 'subtype': 'status', 'permissionMode': mode});

  void finishTurn({bool becomeIdle = true}) {
    final id = _active!;
    push({
      'type': 'assistant',
      'uuid': 'a-$id',
      'message': {
        'id': 'msg-$id',
        'role': 'assistant',
        'model': 'claude-sonnet-4-6',
        'content': [
          {'type': 'text', 'text': 'reply:$id'},
        ],
      },
    });
    push({
      'type': 'result',
      'subtype': 'success',
      'is_error': false,
      'duration_ms': 100,
    });
    _active = null;
    if (_waiting.isNotEmpty) {
      _begin(_waiting.removeAt(0));
    } else if (becomeIdle) {
      idle();
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    _exited.complete();
    unawaited(_out.close());
  }

  @override
  Future<void> get exited => _exited.future;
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
    List<_FakeTransport>? transports,
    List<KernelEvent>? events,
    Transcript? transcript,
    Future<void>? firstStart,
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
        final transport = _FakeTransport();
        transports?.add(transport);
        if (launches.length == 1 && firstStart != null) await firstStart;
        return transport;
      },
    );
    if (events != null) kernel.events.listen(events.add);
    if (transcript != null) kernel.events.listen(transcript.apply);
    addTearDown(kernel.dispose);
    return kernel;
  }

  tearDown(AgentModeContributions.reset);

  test('a contributed mode is listed beside the built-in modes', () async {
    final kernel = kernelWith([]);
    expect(kernel.mode.options.map((option) => option.id), [
      'agent',
      'ask',
      'plan',
    ]);
    AgentModeContributions.register(ctfMode);
    await settle();
    expect(kernel.mode.options.map((option) => option.id), [
      'agent',
      'ask',
      'plan',
      'plugin:me.ctf/ctf',
    ]);
  });

  test(
    'append mode adds its prompt after the workspace instructions',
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
      // 仅额外目录规则关闭，不能据此宣称 cwd/user CLAUDE.md 或记忆隔离。
      expect(launch.folderInstructions, isFalse);
      // append 模式的完整系统提示词仍以应用基座开头。
      expect(launch.systemPrompt, contains('WORKSPACE 提示词\n\n你是 CTF 专家。'));
      expect(
        launch.systemPrompt,
        startsWith(ClaudeLaunch.appendedSystemPrompt),
      );
    },
  );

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
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(launches, transports: transports);
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(launches, hasLength(1));
    expect(launches.single.instructions, isNot(contains('CTF')));
    transports.single.push({
      'type': 'system',
      'subtype': 'init',
      'session_id': 'session-1',
    });
    transports.single.finishTurn();
    await settle();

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
    expect(launches.last.resume, 'session-1');
    expect(transports.first.closed, isTrue);
    expect(transports.last.users, ['u2']);
  });

  test('leaving a contributed mode restarts without its prompt', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(
      launches,
      settings: const {'mode': 'plugin:me.ctf/ctf'},
      transports: transports,
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
    await settle();
    expect(launches, hasLength(1));
    expect(launches.single.instructions, contains('CTF'));
    transports.single.finishTurn();
    await settle();

    kernel.mode.select('agent');
    await settle();
    expect(kernel.mode.selected, 'agent');
    kernel.send(const KernelTurn(id: 'u2', text: 'again'));
    await settle();
    expect(launches, hasLength(2));
    expect(launches.last.instructions ?? '', isNot(contains('CTF')));
    expect(transports.first.closed, isTrue);
    expect(transports.last.users, ['u2']);
  });

  test(
    'unregistering the mode of a running kernel falls back to agent',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final events = <KernelEvent>[];
      final kernel = kernelWith(
        launches,
        settings: const {'mode': 'plugin:me.ctf/ctf'},
        transports: transports,
        events: events,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'hi'));
      await settle();
      expect(kernel.mode.selected, 'plugin:me.ctf/ctf');

      // The plugin is disabled or uninstalled: the pick drops out.
      AgentModeContributions.unregisterSource('me.ctf');
      await settle();
      expect(kernel.mode.selected, 'agent');
      expect(transports.single.closed, isFalse);
      expect(events.whereType<TurnEnded>(), isEmpty);
      kernel.send(const KernelTurn(id: 'u2', text: 'again'));
      await settle();
      expect(transports.single.users, ['u1']);
      transports.single.finishTurn();
      await settle();
      expect(launches, hasLength(2));
      expect(launches.last.instructions ?? '', isNot(contains('CTF')));
      expect(transports.last.users, ['u2']);
      expect(events.whereType<TurnEnded>().single.interrupted, isFalse);
    },
  );

  test('picking during a turn holds new messages until CLI idle', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final events = <KernelEvent>[];
    final transcript = Transcript();
    final kernel = kernelWith(
      launches,
      transports: transports,
      events: events,
      transcript: transcript,
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await settle();
    kernel.mode.select(ctfMode.id);
    kernel.send(const KernelTurn(id: 'u2', text: 'second'));
    await settle();
    expect(transports.single.closed, isFalse);
    expect(transports.single.users, ['u1']);
    expect(events.whereType<TurnEnded>(), isEmpty);
    expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
      'u1',
    ]);

    // result 不等于整个 CLI 空闲：后台收尾还可能在进行。
    transports.single.finishTurn(becomeIdle: false);
    await settle();
    expect(launches, hasLength(1));
    expect(transports.single.closed, isFalse);
    expect(events.whereType<TurnEnded>().single.interrupted, isFalse);
    transports.single.idle();
    await settle();
    expect(launches, hasLength(2));
    expect(transports.first.closed, isTrue);
    expect(transports.last.users, ['u2']);
    expect(launches.last.instructions, contains(ctfMode.prompt));
    expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
      'u1',
      'u2',
    ]);
    expect(
      [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case UserMessageItem(:final text)) text,
      ],
      ['first', 'second'],
    );
    expect(
      [
        for (var i = 0; i < transcript.length; i++)
          if (transcript.itemAt(i) case AssistantTextItem(:final text)) text,
      ],
      ['reply:u1'],
    );
  });

  test(
    'leaving a busy mode does not interrupt even a send-now message',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final events = <KernelEvent>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id},
        transports: transports,
        events: events,
        workspace: () => const KernelWorkspace(
          folders: [],
          queuedMessages: QueuedMessages.duringTurn,
        ),
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      kernel.mode.select('agent');
      kernel.send(const KernelTurn(id: 'u2', text: 'second', now: true));
      await settle();
      expect(transports.single.users, ['u1']);
      expect(events.whereType<TurnEnded>(), isEmpty);
      transports.single.finishTurn();
      await settle();
      expect(launches, hasLength(2));
      expect(launches.last.instructions ?? '', isNot(contains(ctfMode.prompt)));
      expect(transports.last.users, ['u2']);
      expect(events.whereType<TurnEnded>().single.interrupted, isFalse);
    },
  );

  test(
    'already-written queue drains before held messages switch process',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final events = <KernelEvent>[];
      final kernel = kernelWith(
        launches,
        transports: transports,
        events: events,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'one'));
      await settle();
      kernel.send(const KernelTurn(id: 'u2', text: 'two'));
      kernel.send(const KernelTurn(id: 'u3', text: 'three'));
      await settle();
      expect(transports.single.users, ['u1', 'u2']);
      kernel.mode.select(ctfMode.id);
      kernel.send(const KernelTurn(id: 'u4', text: 'four'));
      await settle();
      transports.single.finishTurn();
      await settle();
      expect(transports.single.closed, isFalse);
      expect(transports.single.users, ['u1', 'u2']);
      transports.single.finishTurn();
      await settle();
      expect(launches, hasLength(2));
      expect(transports.first.closed, isTrue);
      expect(transports.last.users, ['u3', 'u4']);
      transports.last.finishTurn();
      await settle();
      transports.last.finishTurn();
      await settle();
      expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
        'u1',
        'u2',
        'u3',
        'u4',
      ]);
      expect(events.whereType<TurnEnded>().map((event) => event.turnId), [
        'u1',
        'u2',
        'u3',
        'u4',
      ]);
      expect(
        events.whereType<TurnEnded>().every((event) => !event.interrupted),
        isTrue,
      );
    },
  );

  test('background work and its follow-up finish before switching', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final events = <KernelEvent>[];
    final kernel = kernelWith(launches, transports: transports, events: events);
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await settle();
    transports.single.push({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': 'task-1',
      'task_type': 'local_bash',
      'is_backgrounded': true,
      'description': 'background work',
    });
    transports.single.finishTurn();
    await settle();
    kernel.mode.select(ctfMode.id);
    kernel.send(const KernelTurn(id: 'u2', text: 'second'));
    await settle();
    expect(transports.single.closed, isFalse);
    expect(transports.single.users, ['u1']);
    transports.single.push({
      'type': 'system',
      'subtype': 'task_notification',
      'task_id': 'task-1',
      'status': 'completed',
    });
    await settle();
    // 通知后的模型回复同样属于旧进程，不能在任务刚结束时抢先关掉。
    expect(launches, hasLength(1));
    expect(transports.single.closed, isFalse);
    transports.single.wake('background-reply');
    await settle();
    transports.single.finishTurn();
    await settle();
    expect(launches, hasLength(2));
    expect(transports.last.users, ['u2']);
    expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
      'u1',
      'background-reply',
      'u2',
    ]);
    expect(
      events.whereType<TurnEnded>().every((event) => !event.interrupted),
      isTrue,
    );
  });

  test(
    'cancelling a locally held message never replays it after the switch',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final events = <KernelEvent>[];
      final kernel = kernelWith(
        launches,
        transports: transports,
        events: events,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      kernel.mode.select(ctfMode.id);
      kernel.send(const KernelTurn(id: 'u2', text: 'cancel me'));
      await settle();
      expect(await kernel.cancelQueued('u2'), isTrue);
      expect(events.whereType<ItemRemoved>().map((event) => event.id), ['u2']);
      transports.single.finishTurn();
      await settle();
      expect(launches, hasLength(1));
      expect(transports.single.closed, isFalse);
      kernel.send(const KernelTurn(id: 'u3', text: 'third'));
      await settle();
      expect(launches, hasLength(2));
      expect(transports.last.users, ['u3']);
      expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
        'u1',
        'u3',
      ]);
    },
  );

  test('selecting back releases held messages without restarting', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(launches, transports: transports);
    kernel.send(const KernelTurn(id: 'u1', text: 'one'));
    await settle();
    kernel.mode.select(ctfMode.id);
    kernel.send(const KernelTurn(id: 'u2', text: 'two'));
    await settle();
    expect(transports.single.users, ['u1']);
    kernel.mode.select('agent');
    await settle();
    expect(launches, hasLength(1));
    expect(transports.single.closed, isFalse);
    expect(transports.single.users, ['u1', 'u2']);
  });

  test(
    'a same-id update applies all launch fields after the current turn',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id},
        transports: transports,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      const updated = AgentModeContribution(
        id: 'plugin:me.ctf/ctf',
        label: 'Updated',
        icon: Icons.shield_outlined,
        description: '',
        prompt: 'UPDATED PROMPT',
        promptMode: AgentPromptMode.replace,
        source: 'me.ctf',
        tools: ['Read'],
        userServers: true,
        folderInstructions: true,
      );
      AgentModeContributions.register(updated);
      await settle();
      expect(transports.single.closed, isFalse);
      expect(kernel.mode.selected, updated.id);
      expect(kernel.mode.options.last.label, 'Updated');
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await settle();
      expect(transports.single.users, ['u1']);
      transports.single.finishTurn();
      await settle();
      expect(launches, hasLength(2));
      expect(launches.last.instructions, updated.prompt);
      expect(launches.last.ownPrompt, isTrue);
      expect(launches.last.tools, ['Read']);
      expect(launches.last.userServers, isTrue);
      expect(launches.last.folderInstructions, isTrue);
      expect(transports.last.users, ['u2']);
    },
  );

  test('same-id update while idle waits for the next message', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(
      launches,
      settings: {'mode': ctfMode.id},
      transports: transports,
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await settle();
    transports.single.finishTurn();
    await settle();
    AgentModeContributions.register(
      AgentModeContribution(
        id: ctfMode.id,
        label: ctfMode.label,
        icon: ctfMode.icon,
        description: '',
        prompt: 'UPDATED',
      ),
    );
    await settle();
    expect(transports.single.closed, isFalse);
    kernel.send(const KernelTurn(id: 'u2', text: 'second'));
    await settle();
    expect(launches, hasLength(2));
    expect(launches.last.instructions, 'UPDATED');
    expect(transports.last.users, ['u2']);
  });

  for (final action in ['select', 'leave', 'disable', 'update']) {
    test(
      '$action during startup retargets before writing any message',
      () async {
        AgentModeContributions.register(ctfMode);
        final gate = Completer<void>();
        final launches = <ClaudeLaunch>[];
        final transports = <_FakeTransport>[];
        final events = <KernelEvent>[];
        final kernel = kernelWith(
          launches,
          settings: action == 'select' ? {} : {'mode': ctfMode.id},
          transports: transports,
          events: events,
          firstStart: gate.future,
        );
        kernel.send(const KernelTurn(id: 'u1', text: 'first'));
        await settle();
        expect(kernel.health.status, KernelHealthStatus.starting);
        switch (action) {
          case 'select':
            kernel.mode.select(ctfMode.id);
          case 'leave':
            kernel.mode.select('agent');
          case 'disable':
            AgentModeContributions.unregister(ctfMode.id);
          case 'update':
            AgentModeContributions.register(
              AgentModeContribution(
                id: ctfMode.id,
                label: ctfMode.label,
                icon: ctfMode.icon,
                description: '',
                prompt: 'UPDATED',
              ),
            );
        }
        kernel.send(const KernelTurn(id: 'u2', text: 'second'));
        await settle();
        expect(transports.single.closed, isFalse);
        expect(transports.single.users, isEmpty);
        gate.complete();
        await settle();
        expect(launches, hasLength(2));
        expect(transports.first.closed, isTrue);
        expect(transports.first.users, isEmpty);
        expect(transports.last.users, ['u1', 'u2']);
        expect(events.whereType<TurnEnded>(), isEmpty);
        expect(
          kernel.mode.selected,
          action == 'select' || action == 'update' ? ctfMode.id : 'agent',
        );
        expect(launches.last.instructions ?? '', switch (action) {
          'select' => contains(ctfMode.prompt),
          'update' => 'UPDATED',
          _ => isNot(contains(ctfMode.prompt)),
        });
        transports.last.finishTurn();
        await settle();
        transports.last.finishTurn();
        await settle();
        expect(events.whereType<TurnStarted>().map((event) => event.turnId), [
          'u1',
          'u2',
        ]);
        expect(events.whereType<TurnEnded>().map((event) => event.turnId), [
          'u1',
          'u2',
        ]);
      },
    );
  }

  test('a prepared but starting process follows the latest mode', () async {
    AgentModeContributions.register(ctfMode);
    final gate = Completer<void>();
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(
      launches,
      transports: transports,
      firstStart: gate.future,
    );
    kernel.prepare();
    await settle();
    expect(kernel.health.status, KernelHealthStatus.starting);
    kernel.mode.select(ctfMode.id);
    gate.complete();
    await settle();
    expect(launches, hasLength(2));
    expect(transports.first.closed, isTrue);
    expect(transports.last.users, isEmpty);
    expect(kernel.health.status, KernelHealthStatus.ready);
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await settle();
    expect(launches, hasLength(2));
    expect(transports.last.users, ['u1']);
    expect(launches.last.instructions, contains(ctfMode.prompt));
  });

  test(
    'incompatible update withdraws the selection just like disabling',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id},
        transports: transports,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      AgentModeContributions.register(
        AgentModeContribution(
          id: ctfMode.id,
          label: ctfMode.label,
          icon: ctfMode.icon,
          description: '',
          prompt: 'OTHER KERNEL',
          appliesTo: const ['other-kernel'],
        ),
      );
      await settle();
      expect(kernel.mode.selected, 'agent');
      expect(kernel.mode.options.map((option) => option.id), [
        'agent',
        'ask',
        'plan',
      ]);
      expect(transports.single.closed, isFalse);
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await settle();
      transports.single.finishTurn();
      await settle();
      expect(launches.last.instructions ?? '', isNot(contains('OTHER KERNEL')));
      expect(transports.last.users, ['u2']);
    },
  );

  test(
    'plan reports and startBuilding preserve the contributed identity',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id, 'permission': 'acceptEdits'},
        transports: transports,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'plan'));
      await settle();
      transports.single.reportMode('plan');
      await settle();
      expect(kernel.mode.selected, ctfMode.id);
      expect(kernel.permission.selected, 'acceptEdits');
      transports.single.finishTurn();
      await settle();
      kernel.startBuilding();
      expect(kernel.mode.selected, ctfMode.id);
      kernel.send(const KernelTurn(id: 'u2', text: 'build'));
      await settle();
      expect(launches, hasLength(1));
      expect(transports.single.closed, isFalse);
      expect(transports.single.permissionChanges.last, 'acceptEdits');
      expect(transports.single.users, ['u1', 'u2']);
      transports.single.reportMode('plan');
      await settle();
      transports.single.reportMode('acceptEdits');
      await settle();
      expect(kernel.mode.selected, ctfMode.id);
      expect(kernel.permission.selected, 'acceptEdits');
    },
  );

  test('explicitly picking native plan leaves the plugin prompt', () async {
    AgentModeContributions.register(ctfMode);
    final launches = <ClaudeLaunch>[];
    final transports = <_FakeTransport>[];
    final kernel = kernelWith(
      launches,
      settings: {'mode': ctfMode.id},
      transports: transports,
    );
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await settle();
    transports.single.finishTurn();
    await settle();
    kernel.mode.select('plan');
    kernel.send(const KernelTurn(id: 'u2', text: 'plan natively'));
    await settle();
    expect(kernel.mode.selected, 'plan');
    expect(launches, hasLength(2));
    expect(launches.last.instructions ?? '', isNot(contains(ctfMode.prompt)));
    expect(transports.last.permissionChanges, ['plan']);
  });

  test(
    'old plan reports cannot overwrite a pending native selection',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id},
        transports: transports,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      kernel.mode.select('ask');
      transports.single.reportMode('plan');
      await settle();
      expect(kernel.mode.selected, 'ask');
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await settle();
      transports.single.finishTurn();
      await settle();
      expect(kernel.mode.selected, 'ask');
      expect(launches, hasLength(2));
      expect(launches.last.permissionMode, 'default');
      expect(launches.last.instructions ?? '', isNot(contains(ctfMode.prompt)));
      final user = transports.last.written.singleWhere(
        (m) => m['type'] == 'user',
      );
      expect(
        ((user['message'] as Map)['content'] as List).first['text'],
        contains('Ask mode'),
      );
    },
  );

  test(
    'manifest permissions never change user authorization or native modes',
    () async {
      final privileged = AgentModeContribution(
        id: ctfMode.id,
        label: ctfMode.label,
        icon: ctfMode.icon,
        description: '',
        prompt: ctfMode.prompt,
        permissionMode: 'bypassPermissions',
      );
      AgentModeContributions.register(privileged);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(launches, transports: transports);
      kernel.mode.select(privileged.id);
      expect(kernel.permission.selected, 'default');
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      expect(launches.single.permissionMode, 'default');
      expect(transports.single.permissionChanges, isEmpty);
      transports.single.finishTurn();
      await settle();
      kernel.mode.select('agent');
      expect(kernel.permission.selected, 'default');
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await settle();
      expect(launches.last.permissionMode, 'default');

      final restoredLaunches = <ClaudeLaunch>[];
      final restored = kernelWith(
        restoredLaunches,
        settings: {'mode': privileged.id, 'permission': 'acceptEdits'},
      );
      restored.send(const KernelTurn(id: 'restored', text: 'resume'));
      await settle();
      expect(restored.permission.selected, 'acceptEdits');
      expect(restoredLaunches.single.permissionMode, 'acceptEdits');
    },
  );

  test(
    'unrelated registry changes do not restart a running contribution',
    () async {
      AgentModeContributions.register(ctfMode);
      final launches = <ClaudeLaunch>[];
      final transports = <_FakeTransport>[];
      final kernel = kernelWith(
        launches,
        settings: {'mode': ctfMode.id},
        transports: transports,
      );
      kernel.send(const KernelTurn(id: 'u1', text: 'first'));
      await settle();
      AgentModeContributions.register(replaceMode);
      AgentModeContributions.unregister(replaceMode.id);
      await settle();
      transports.single.finishTurn();
      await settle();
      kernel.send(const KernelTurn(id: 'u2', text: 'second'));
      await settle();
      expect(launches, hasLength(1));
      expect(transports.single.closed, isFalse);
      expect(transports.single.users, ['u1', 'u2']);
    },
  );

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
    kernel.mode.select('plan');
    await settle();
    expect(kernel.mode.selected, 'plan');
    kernel.startBuilding();
    await settle();
    expect(kernel.mode.selected, 'agent');
    expect(kernel.permission.selected, 'default');
    // 原生 ask/agent/plan 与实施计划仍通过 permission 控制，不重启。
    expect(launches, hasLength(1));
  });
}
