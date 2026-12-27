import 'dart:async';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_registry.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the user stops, stops: a CLI that does not is ended, and what they
/// sent since goes to a new one.
void main() {
  const wait = Duration(milliseconds: 100);
  late List<_Cli> started;
  late ClaudeCodeKernel kernel;
  late Transcript transcript;

  /// The conversation, each CLI of it started as [as] says, the first first.
  void talk(List<_Stops> as) {
    started = [];
    kernel = ClaudeCodeKernel(
      KernelRegistry.claudeCode,
      const KernelContext(cwd: '/tmp'),
      stopTimeout: wait,
      start: (_) async {
        final cli = _Cli(as[started.length]);
        started.add(cli);
        return cli;
      },
    );
    addTearDown(kernel.dispose);
    transcript = Transcript();
    kernel.events.listen(transcript.apply);
  }

  Future<void> until(bool Function() test) async {
    for (var i = 0; i < 300 && !test(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(test(), isTrue);
  }

  List<String> replies() => [
    for (final (_, item) in transcript.liveItems)
      if (item is AssistantTextItem) item.text,
  ];

  test('one that does not answer is ended, and the next message, sent '
      'meanwhile, goes to a new one', () async {
    talk([_Stops.never, _Stops.atOnce]);
    kernel.send(const KernelTurn(id: 'one', text: 'hang'));
    await until(() => started.length == 1 && started[0].asked.isNotEmpty);
    kernel.cancel();
    kernel.send(const KernelTurn(id: 'two', text: 'answer'));
    await until(() => replies().isNotEmpty);
    expect(started[0].closed, isTrue);
    expect(started, hasLength(2));
    expect(started[1].asked, ['two']);
    expect(replies(), ['Done: two']);
  });

  test('an explicit refusal to stop does not kill a responsive CLI', () async {
    talk([_Stops.refuses]);
    kernel.send(const KernelTurn(id: 'one', text: 'hang'));
    await until(() => started.length == 1 && started[0].asked.isNotEmpty);
    kernel.cancel();
    await Future<void>.delayed(wait * 4);
    expect(started[0].closed, isFalse);
  });

  test('one that says it stops, and is still at it, is ended too', () async {
    talk([_Stops.saysSo, _Stops.atOnce]);
    kernel.send(const KernelTurn(id: 'one', text: 'hang'));
    await until(() => started.length == 1 && started[0].asked.isNotEmpty);
    kernel.cancel();
    await until(() => started[0].closed);
    expect(kernel.health.status, KernelHealthStatus.idle);
    // None is started for nothing.
    expect(started, hasLength(1));
  });

  test('one that stopped goes on, however long its next turn', () async {
    talk([_Stops.atOnce]);
    kernel.send(const KernelTurn(id: 'one', text: 'hang'));
    await until(() => started.length == 1 && started[0].asked.isNotEmpty);
    kernel.cancel();
    kernel.send(const KernelTurn(id: 'two', text: 'hang'));
    await Future<void>.delayed(wait * 4);
    expect(started[0].closed, isFalse);
    expect(started, hasLength(1));
  });
}

/// What a CLI does, told to stop.
enum _Stops { atOnce, saysSo, never, refuses }

/// A CLI that answers each message, but one that says `hang`: at that until
/// it is stopped.
class _Cli implements ClaudeCodeTransport {
  _Cli(this.stops);

  final _Stops stops;
  final asked = <String>[];
  bool closed = false;
  bool _hangs = false;

  final _out = StreamController<Map<String, Object?>>();
  final _exited = Completer<void>();

  @override
  Stream<Map<String, Object?>> get messages => _out.stream;

  @override
  Future<void> get exited => _exited.future;

  void _state(String state) => _out.add({
    'type': 'system',
    'subtype': 'session_state_changed',
    'state': state,
  });

  void _end() {
    _hangs = false;
    _out.add({'type': 'result', 'subtype': 'success', 'is_error': false});
    _state('idle');
  }

  @override
  void write(Map<String, Object?> message) {
    if (closed) return;
    switch (message) {
      case {
        'type': 'control_request',
        'request_id': final id,
        'request': {'subtype': final subtype},
      }:
        if (subtype == 'interrupt' && stops == _Stops.never) return;
        if (subtype == 'interrupt' && stops == _Stops.refuses) {
          _out.add({
            'type': 'control_response',
            'response': {
              'subtype': 'error',
              'request_id': id,
              'error': 'not interruptible',
            },
          });
          return;
        }
        _out.add({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': id,
            'response': {'commands': const [], 'models': const []},
          },
        });
        if (subtype == 'interrupt' && stops == _Stops.atOnce && _hangs) _end();
      case {'type': 'user', 'uuid': final String id}:
        // At it still: it reads nothing.
        if (_hangs) return;
        asked.add(id);
        _state('running');
        if ('$message'.contains('hang')) {
          _hangs = true;
          return;
        }
        _out.add({
          'type': 'assistant',
          'uuid': 'a-$id',
          'message': {
            'id': 'm-$id',
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'Done: $id'},
            ],
          },
        });
        _end();
    }
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    _exited.complete();
    unawaited(_out.close());
  }
}
