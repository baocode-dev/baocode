import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/codex/codex_kernel.dart';
import 'package:baocode/kernel/codex/codex_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_event_codec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CodexKernel.send parses <agent-message> into fromAgent/fromSession '
      'and keeps normal user messages plain', () async {
    final transport = _FakeCodexTransport();
    final descriptor = KernelDescriptor(
      id: 'codex',
      label: 'Codex',
      icon: Icons.terminal,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    final kernel = CodexKernel(descriptor, transport);
    final events = <KernelEvent>[];
    final sub = kernel.events.listen(events.add);
    addTearDown(() async {
      await sub.cancel();
      kernel.dispose();
    });

    kernel.send(
      const KernelTurn(
        id: 't1',
        text:
            '<agent-message from="指挥官" session="coord-1">Implement login API</agent-message>',
      ),
    );
    kernel.send(const KernelTurn(id: 't2', text: 'Normal user message'));
    await Future<void>.delayed(Duration.zero);

    final users = [
      for (final e in events)
        if (e case ItemUpserted(:final UserMessageItem item)) item,
    ];
    expect(users, hasLength(2));
    expect(users[0].fromAgent, '指挥官');
    expect(users[0].fromSession, 'coord-1');
    expect(users[0].text, 'Implement login API');
    expect(users[1].fromAgent, isNull);
    expect(users[1].fromSession, isNull);
    expect(users[1].text, 'Normal user message');
  });

  test('PluginEventCodec.decodeChatItem falls back to parsing <agent-message> '
      'when fromAgent is absent', () {
    final parsed =
        PluginEventCodec.decodeChatItem({
              't': 'user',
              'text':
                  '<agent-message from="后端" session="worker-be">API schema ready</agent-message>',
            })
            as UserMessageItem;
    expect(parsed.fromAgent, '后端');
    expect(parsed.fromSession, 'worker-be');
    expect(parsed.text, 'API schema ready');

    // Explicit fromAgent is respected without re-stripping text.
    final explicit =
        PluginEventCodec.decodeChatItem({
              't': 'user',
              'text': 'Hello peer',
              'fromAgent': '前端',
              'fromSession': 'worker-fe',
            })
            as UserMessageItem;
    expect(explicit.fromAgent, '前端');
    expect(explicit.fromSession, 'worker-fe');
    expect(explicit.text, 'Hello peer');
  });

  test('ClaudeTranslator detects .scheduler Write/Edit/MultiEdit into a single '
      'in-place SchedulerItem without PlanWritten or FileEdited', () {
    final events = <KernelEvent>[];
    var seq = 0;
    final translator = ClaudeTranslator(
      emit: events.add,
      nextSeq: () => ++seq,
    );
    const schedulerPath = '/state/schedulers/abc123.scheduler';
    const initialJson = '{"version":1,"title":"Team A","roles":[]}';

    // 1. Write creates SchedulerItem (writes: 1).
    translator.translate({
      'type': 'assistant',
      'message': {
        'id': 'm1',
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': 'call_w1',
            'name': 'Write',
            'input': {'file_path': schedulerPath, 'content': initialJson},
          },
        ],
      },
    });
    final afterWrite = events.whereType<ItemUpserted>().last;
    expect(afterWrite.id, 'call_w1');
    expect(afterWrite.item, isA<SchedulerItem>());
    final item1 = afterWrite.item as SchedulerItem;
    expect(item1.path, schedulerPath);
    expect(item1.round, 1);
    expect(item1.writes, 1);
    expect(item1.rawText, initialJson);

    // 2. Write result bumps writes (writes: 2) and emits NO PlanWritten / FileEdited.
    translator.translate({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'call_w1',
            'content': 'Wrote file',
          },
        ],
      },
    });
    expect(events.whereType<PlanWritten>(), isEmpty);
    expect(events.whereType<FileEdited>(), isEmpty);
    final item2 = events.whereType<ItemUpserted>().last.item as SchedulerItem;
    expect(item2.writes, 2);

    // 3. Edit on the same .scheduler path updates the SAME card id in place,
    // removes raw tool row id, updates rawText, and bumps writes.
    translator.translate({
      'type': 'assistant',
      'message': {
        'id': 'm2',
        'role': 'assistant',
        'content': [
          {
            'type': 'tool_use',
            'id': 'call_e1',
            'name': 'Edit',
            'input': {
              'file_path': schedulerPath,
              'old_string': '"Team A"',
              'new_string': '"Team B"',
            },
          },
        ],
      },
    });
    expect(
      events.whereType<ItemRemoved>().map((e) => e.id),
      contains('call_e1'),
    );
    final afterEdit = events.whereType<ItemUpserted>().last;
    expect(afterEdit.id, 'call_w1');
    final item3 = afterEdit.item as SchedulerItem;
    expect(item3.writes, 3);
    expect(item3.rawText, '{"version":1,"title":"Team B","roles":[]}');

    // Edit completion bumps writes again (writes: 4) with zero FileEdited/PlanWritten.
    translator.translate({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'call_e1',
            'content': 'Edited file',
          },
        ],
      },
    });
    expect(events.whereType<PlanWritten>(), isEmpty);
    expect(events.whereType<FileEdited>(), isEmpty);
    final item4 = events.whereType<ItemUpserted>().last.item as SchedulerItem;
    expect(item4.writes, 4);

    // 4. permission_denied on a scheduler call does not overwrite with a tool row.
    final countBeforeDeny = events.length;
    translator.translate({
      'type': 'system',
      'subtype': 'permission_denied',
      'tool_use_id': 'call_e1',
    });
    expect(events.length, countBeforeDeny);
  });

  test('ClaudeCodeKernel._hookCallback skips ChangeReview watch for .scheduler '
      'paths while still notifying for regular files', () async {
    final transport = _HookTestTransport();
    late KernelDescriptor descriptor;
    descriptor = KernelDescriptor(
      id: 'claude-code',
      label: 'Claude Code',
      icon: Icons.auto_awesome,
      description: '',
      create: (_) => throw UnimplementedError(),
    );
    final kernel = ClaudeCodeKernel(
      descriptor,
      const KernelContext(cwd: '/project'),
      start: (_) async => transport,
    );
    final watch = _RecordingEditWatch();
    kernel.editWatch = watch;
    addTearDown(kernel.dispose);

    kernel.send(const KernelTurn(id: 't1', text: 'hello'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Locate the registered hook callback id for PreToolUse (beforeEdit).
    final initReq = transport.written.firstWhere(
      (m) =>
          m['type'] == 'control_request' &&
          (m['request'] as Map?)?['subtype'] == 'initialize',
    );
    final hooks =
        ((initReq['request'] as Map)['hooks'] as Map)['PreToolUse'] as List;
    final beforeEditHookId =
        ((hooks.first as Map)['hookCallbackIds'] as List).first as String;

    // 1. Trigger hook for a .scheduler file -> watch MUST NOT be called.
    transport.emit({
      'type': 'control_request',
      'request_id': 'hook-1',
      'request': {
        'subtype': 'hook_callback',
        'callback_id': beforeEditHookId,
        'input': {
          'tool_input': {'file_path': '/state/schedulers/xyz.scheduler'},
        },
      },
    });
    // 2. Trigger hook for a normal project file -> watch MUST be called.
    transport.emit({
      'type': 'control_request',
      'request_id': 'hook-2',
      'request': {
        'subtype': 'hook_callback',
        'callback_id': beforeEditHookId,
        'input': {
          'tool_input': {'file_path': '/project/lib/main.dart'},
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(watch.beforePaths, ['/project/lib/main.dart']);
  });
}

class _FakeCodexTransport implements CodexTransport {
  final _out = StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    final id = message['id'];
    switch (message['method']) {
      case 'initialize':
        _out.add({'id': id, 'result': const {}});
      case 'thread/start':
        _out.add({
          'id': id,
          'result': {
            'thread': {'id': 'thr-1'},
          },
        });
      case 'turn/start':
        _out.add({
          'id': id,
          'result': {
            'turn': {'id': 'srv-turn-1'},
          },
        });
    }
  }

  @override
  void close() => _out.close();
}

class _HookTestTransport implements ClaudeCodeTransport {
  final _out = StreamController<Map<String, Object?>>.broadcast();
  final List<Map<String, Object?>> written = [];

  void emit(Map<String, Object?> message) => _out.add(message);

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  void write(Map<String, Object?> message) {
    written.add(message);
    if (message case {
      'type': 'control_request',
      'request_id': final String reqId,
      'request': {'subtype': 'initialize'},
    }) {
      _out.add({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': reqId,
          'response': {'commands': [], 'models': []},
        },
      });
    }
  }

  @override
  void close() => _out.close();

  @override
  Future<void> get exited => Future.value();
}

class _RecordingEditWatch implements EditWatch {
  final List<String> beforePaths = [];
  final List<String> afterPaths = [];

  @override
  Future<void> beforeEdit(String path) async => beforePaths.add(path);

  @override
  Future<void> afterEdit(String path) async => afterPaths.add(path);
}
