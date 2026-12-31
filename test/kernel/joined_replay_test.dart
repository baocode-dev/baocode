import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/queued_messages.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kernel_test.dart' show FakeCli, claude;

void main() {
  group('joined messages read back from a kept session', () {
    Map<String, Object?> joined(
      String id,
      String text,
      Object? origin, {
      String mode = 'prompt',
    }) => {
      'type': 'attachment',
      'uuid': 'at-$id',
      'timestamp': '2026-10-05T10:00:00Z',
      'attachment': {
        'type': 'queued_command',
        'commandMode': mode,
        'source_uuid': id,
        'origin': ?origin,
        'prompt': [
          {'type': 'text', 'text': text},
        ],
      },
    };

    List<UserMessageItem> users(Transcript transcript) => [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case final UserMessageItem item) item,
    ];

    test('read back, task notifications out, kept twice shown once', () {
      final transcript = Transcript();
      var seq = 0;
      final translator = ClaudeTranslator(
        emit: transcript.apply,
        nextSeq: () => ++seq,
      )..replaying = true;
      [
        joined('u2', 'typed on the phone while at work', {'kind': 'human'}),
        joined('u3', 'typed on the desktop while at work', null),
        joined('u4', 'a task is done', {'kind': 'task-notification'}),
        joined('u5', 'a task is done', null, mode: 'task-notification'),
        joined('u2', 'typed on the phone while at work', {'kind': 'human'}),
      ].forEach(translator.translate);
      translator.endReplay();
      expect(users(transcript).map((m) => m.text).toList(), [
        'typed on the phone while at work',
        'typed on the desktop while at work',
      ]);
      expect(users(transcript).every((m) => m.fromAgent == null), isTrue);
    });

    test(
      'injected notes are stripped and agent messages keep their sender',
      () {
        final transcript = Transcript();
        var seq = 0;
        final translator = ClaudeTranslator(
          emit: transcript.apply,
          nextSeq: () => ++seq,
        )..replaying = true;
        translator
          ..translate({
            'type': 'attachment',
            'uuid': 'at-u6',
            'timestamp': '2026-10-05T10:00:01Z',
            'attachment': {
              'type': 'queued_command',
              'commandMode': 'prompt',
              'source_uuid': 'u6',
              'origin': {'kind': 'human'},
              'prompt':
                  '<system-reminder>Reply suggestions still on.</system-reminder>\n'
                  'real phone text',
            },
          })
          ..translate({
            'type': 'attachment',
            'uuid': 'at-u7',
            'timestamp': '2026-10-05T10:00:02Z',
            'attachment': {
              'type': 'queued_command',
              'commandMode': 'prompt',
              'source_uuid': 'u7',
              'prompt': [
                {
                  'type': 'text',
                  'text':
                      '<system-reminder>Orchestrator mode</system-reminder>',
                },
                {
                  'type': 'text',
                  'text':
                      '<agent-message from="worker-1" session="s-9">'
                      '[done] ok</agent-message>',
                },
              ],
            },
          })
          ..translate({
            'type': 'attachment',
            'uuid': 'at-u8',
            'timestamp': '2026-10-05T10:00:03Z',
            'attachment': {
              'type': 'queued_command',
              'commandMode': 'prompt',
              'source_uuid': 'u8',
              'prompt': '<system-reminder>reminder only</system-reminder>',
            },
          });
        translator.endReplay();
        final all = users(transcript);
        expect(all.map((m) => m.text).toList(), [
          'real phone text',
          '[done] ok',
        ]);
        expect(all.last.fromAgent, 'worker-1');
        expect(all.last.fromSession, 's-9');
        expect(all.every((m) => !m.text.contains('<system-reminder>')), isTrue);
      },
    );
  });

  test('a joined message read back with the earlier one in front shows only '
      'its own blocks', () async {
    QueuedMessages.current = () => QueuedMessages.duringTurn;
    addTearDown(() => QueuedMessages.current = () => QueuedMessages.fallback);
    final cli = FakeCli();
    final (:kernel, :transcript, events: _) = claude(cli);
    addTearDown(kernel.dispose);
    kernel.send(const KernelTurn(id: 'u1', text: 'first'));
    await pumpEventQueue();
    cli
      ..push({
        'type': 'system',
        'subtype': 'init',
        'session_id': 's1',
        'capabilities': ['interrupt_send_now_v1'],
      })
      ..push({
        'type': 'assistant',
        'uuid': 'a1',
        'message': {
          'id': 'm1',
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 't1',
              'name': 'Bash',
              'input': {'command': 'sleep 600'},
            },
          ],
        },
      });
    await pumpEventQueue();
    kernel
      ..send(const KernelTurn(id: 'u2', text: 'second'))
      ..send(const KernelTurn(id: 'u3', text: 'third'));
    await pumpEventQueue();
    expect([for (final m in cli.users) m['uuid']], ['u1', 'u2', 'u3']);

    Map<String, Object?> replay(String id, List<String> texts) => {
      'type': 'user',
      'uuid': id,
      'isReplay': true,
      'message': {
        'role': 'user',
        'content': [
          for (final text in texts) {'type': 'text', 'text': text},
        ],
      },
    };
    cli
      ..push({
        'type': 'command_lifecycle',
        'command_uuid': 'u2',
        'state': 'started',
      })
      ..push({
        'type': 'command_lifecycle',
        'command_uuid': 'u3',
        'state': 'started',
      })
      // As the CLI reads it back: the one before, ending its line, then its own.
      ..push(replay('u2', ['second']))
      ..push(replay('u3', ['second\n', 'third']));
    await pumpEventQueue();
    final texts = [
      for (var i = 0; i < transcript.length; i++)
        if (transcript.itemAt(i) case UserMessageItem(:final text)) text,
    ];
    expect(texts, ['first', 'second', 'third']);
  });
}
