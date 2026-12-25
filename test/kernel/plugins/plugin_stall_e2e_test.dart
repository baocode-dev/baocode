import 'dart:async';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart' show SessionStore;
import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/claude_code/claude_code_transport.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/kernel/plugins/plugin_claude_transport.dart';
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';

class _HungPluginKernel with KernelEventSource implements AgentKernel {
  _HungPluginKernel({required this.ignoreCancel, required this.instanceIndex});

  final bool ignoreCancel;
  final int instanceIndex;
  final List<KernelTurn> sentTurns = [];
  bool cancelCalled = false;
  bool disposed = false;
  KernelTurn? _active;

  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'hung-plugin',
    label: 'Hung Plugin',
    icon: Icons.hub_outlined,
    description: 'Test plugin',
    create: (_) => this,
  );

  @override
  KernelHealth get health => KernelHealth.ready;

  @override
  String? get sessionId => 'sess-$instanceIndex';

  @override
  void prepare() {}

  @override
  void send(KernelTurn turn) {
    sentTurns.add(turn);
    _active = turn;
    emit(TurnStarted(nextSeq, turn.id));
    if (turn.text == 'HANG') {
      // Deliberately never emit TurnEnded.
      return;
    }
    scheduleMicrotask(() {
      if (disposed) return;
      emit(
        ItemUpserted(
          nextSeq,
          '${turn.id}:a',
          AssistantTextItem('reply-$instanceIndex:${turn.text}'),
        ),
      );
      emit(TurnEnded(nextSeq, turn.id));
    });
  }

  @override
  void answer(String requestId, InteractionAnswer answer) {}

  @override
  void cancel() {
    cancelCalled = true;
    if (!ignoreCancel && _active != null) {
      final turnId = _active!.id;
      _active = null;
      scheduleMicrotask(() {
        if (disposed) return;
        emit(TurnEnded(nextSeq, turnId, interrupted: true));
      });
    }
  }

  @override
  void restart() {}

  @override
  void release() {}

  @override
  void dispose() {
    disposed = true;
    closeEvents();
  }

  @override
  Future<void> get stopped async {}
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('baocode-plugin-stall-');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<Map<String, Object?>> waitForResult(
    Stream<Map<String, Object?>> stream,
    void Function() trigger,
  ) {
    final completer = Completer<Map<String, Object?>>();
    late StreamSubscription<Map<String, Object?>> sub;
    sub = stream.listen((msg) {
      if (msg['type'] == 'result' && !completer.isCompleted) {
        completer.complete(msg);
        unawaited(sub.cancel());
      }
    });
    trigger();
    return completer.future.timeout(const Duration(seconds: 3));
  }

  test(
    'interrupt force-recycles hung plugin after cancelGrace and next turn succeeds on fresh plugin',
    () async {
      final created = <_HungPluginKernel>[];
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: tempDir.path,
          resume: 'conv-stall-1',
          pluginId: 'hung-plugin',
        ),
        pluginId: 'hung-plugin',
        label: 'Hung Plugin',
        store: SessionStore(sessionId: 'conv-stall-1', cwd: tempDir.path),
        cancelGrace: const Duration(milliseconds: 80),
        createKernel: (_) {
          final k = _HungPluginKernel(
            ignoreCancel: true,
            instanceIndex: created.length + 1,
          );
          created.add(k);
          return k;
        },
      );
      addTearDown(transport.close);

      final seen = <Map<String, Object?>>[];
      final sub = transport.messages.listen(seen.add);
      addTearDown(sub.cancel);

      // Start hung turn.
      final firstResult = waitForResult(transport.messages, () {
        transport.write({
          'type': 'user',
          'uuid': 'u-hang',
          'message': {'role': 'user', 'content': 'HANG'},
        });
      });

      // Wait until the hung plugin received the turn.
      while (created.isEmpty || created.first.sentTurns.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Send interrupt: plugin ignores cancel(), so cancelGrace forces disposal and turn completion.
      transport.write({
        'type': 'control_request',
        'request_id': 'req-int-1',
        'request': {'subtype': 'interrupt'},
      });

      final res1 = await firstResult;
      expect(res1['subtype'], 'error_during_execution');
      expect(created.first.cancelCalled, isTrue);
      expect(created.first.disposed, isTrue);

      // Follow-up turn creates a fresh plugin instance and completes normally.
      final res2 = await waitForResult(transport.messages, () {
        transport.write({
          'type': 'user',
          'uuid': 'u-ok',
          'message': {'role': 'user', 'content': 'hello'},
        });
      });
      expect(res2['subtype'], 'success');
      expect(created, hasLength(2));
      expect(created[1].disposed, isFalse);
      expect(
        seen.any(
          (m) =>
              m['type'] == 'assistant' &&
              '${m['message']}'.contains('reply-2:hello'),
        ),
        isTrue,
      );
    },
  );

  test(
    'responsive plugin cancel completes before cancelGrace without disposing plugin',
    () async {
      final created = <_HungPluginKernel>[];
      final transport = await PluginClaudeTransport.start(
        ClaudeLaunch(
          cwd: tempDir.path,
          resume: 'conv-stall-2',
          pluginId: 'hung-plugin',
        ),
        pluginId: 'hung-plugin',
        label: 'Hung Plugin',
        store: SessionStore(sessionId: 'conv-stall-2', cwd: tempDir.path),
        cancelGrace: const Duration(milliseconds: 150),
        createKernel: (_) {
          final k = _HungPluginKernel(
            ignoreCancel: false,
            instanceIndex: created.length + 1,
          );
          created.add(k);
          return k;
        },
      );
      addTearDown(transport.close);

      final firstResult = waitForResult(transport.messages, () {
        transport.write({
          'type': 'user',
          'uuid': 'u-cancel-ok',
          'message': {'role': 'user', 'content': 'HANG'},
        });
      });

      while (created.isEmpty || created.first.sentTurns.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      transport.write({
        'type': 'control_request',
        'request_id': 'req-int-2',
        'request': {'subtype': 'interrupt'},
      });

      final res1 = await firstResult;
      expect(res1['subtype'], 'error_during_execution');

      // Wait past cancelGrace to verify timer was cancelled and plugin was NOT disposed.
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(created, hasLength(1));
      expect(created.first.disposed, isFalse);

      // Next turn reuses the same warm plugin instance.
      final res2 = await waitForResult(transport.messages, () {
        transport.write({
          'type': 'user',
          'uuid': 'u-warm',
          'message': {'role': 'user', 'content': 'still-warm'},
        });
      });
      expect(res2['subtype'], 'success');
      expect(created, hasLength(1));
    },
  );
}
